#include "bike_rtos.h"
#include "cmsis_os2.h"
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "gps.h"
#include "qspi_flash.h"
#include "fifo_flash.h"
#include "link.h"
#include "accel.h"
extern void SystemClock_Config(void);

/* ---------- Paramètres ---------- */
#define HDOP_MAX_STORE     10.0f      /* on ne stocke que les points assez précis */
#define T_VEILLE_MS    60000UL    /* position inchangée pendant 1 min -> VEILLE */
#define T_STOP_MS      600000UL   /* aucune activité pendant 10 min -> STOP (Stop 2), doit être > T_VEILLE_MS */
#define MOVE_RADIUS_M  10.0       /* déplacement (m) au-delà duquel le vélo est considéré en mouvement */
#define STORE_PERIOD_MS    900UL     /* un point stocké par seconde environ */
#define HIST_BATCH         10        /* points envoyés par commande H */
#define GPS_WAIT_MS        1500UL    /* attente max d'une trame GPS */

/* ---------- Objets FreeRTOS ---------- */
static osSemaphoreId_t Sem0, Sem1, Sem2, Sem3;
static osMessageQueueId_t GPS_Queue, BLE_Queue, History_Queue;
static osThreadId_t th_bike, th_gps, th_mem, th_ble;

/* ---------- État partagé (protégé par le jeton : une seule tâche active) ---------- */
typedef enum { REQ_NONE = 0, REQ_HISTORY, REQ_ACK, REQ_COUNT, REQ_CLEAR } Request_t;

static volatile Request_t Request = REQ_NONE;
#define History_Flag   (Request == REQ_HISTORY)

static volatile uint8_t Btn_Interrupt = 0;   /* mis à 1 par l'interruption du bouton B1 (PC13) */
static volatile uint8_t Acc_Interrupt = 0;   /* mis à 1 par l'interruption de l'accéléromètre (PD11) */
typedef enum { MODE_PRET, MODE_VEILLE, MODE_STOP } PowerMode_t;
static PowerMode_t mode = MODE_PRET;
static uint32_t sent_count = 0;              /* points du dernier lot H */
static char     reply[32]  = "";             /* réponse à envoyer : C, / K, / E, */

/* ---------- Détection de mouvement par la position GPS ---------- */
static uint32_t last_activity = 0;           /* dernier signe d'activité : commande, B1 ou déplacement */
static bool     gps_asleep = false;          /* GPS en mode backup (uniquement en STOP) */
static bool     ref_valid = false;           /* position de référence connue ? */
static double   ref_lat, ref_lon;            /* position de référence (dernier point "immobile") */

/* Distance approchée en mètres entre deux points proches */
static double dist_m(double lat1, double lon1, double lat2, double lon2)
{
    const double k = 111320.0;                                   /* mètres par degré de latitude */
    double dy = (lat2 - lat1) * k;
    double dx = (lon2 - lon1) * k * cos(lat1 * 3.14159265358979 / 180.0);
    return sqrt(dx * dx + dy * dy);
}

/* Appelée à chaque nouvelle position (par GPS_Get_Data en PRÊT, par Bike_State en VEILLE).
   Le GPS bouge toujours de quelques mètres même à l'arrêt : on compare donc à une
   position de référence avec un rayon MOVE_RADIUS_M, et non à une égalité exacte. */
static void motion_update(const GPS_Data_t *g)
{
    bool good = g->fix && g->hdop > 0.0f && g->hdop <= HDOP_MAX_STORE;
    if (!good) return;                                           /* position inexploitable : on ignore */

    uint32_t now = osKernelGetTickCount();
    if (g->speed_kmh >= 3.0f) last_activity = now;               /* vitesse mesurée : le vélo roule */
    if (!ref_valid)                                              /* première bonne position */
    {
        ref_lat = g->lat; ref_lon = g->lon;
        ref_valid = true;
        last_activity = now;
        return;
    }
    if (dist_m(ref_lat, ref_lon, g->lat, g->lon) > MOVE_RADIUS_M)
    {
        ref_lat = g->lat; ref_lon = g->lon;                      /* nouvelle référence */
        last_activity = now;                                     /* le vélo a bougé */
    }
}

/* ---------- Interruptions externes ---------- */
void HAL_GPIO_EXTI_Callback(uint16_t GPIO_Pin)
{
    if      (GPIO_Pin == GPIO_PIN_13) Btn_Interrupt = 1;      /* bouton B1 */
    else if (GPIO_Pin == GPIO_PIN_11) Acc_Interrupt = 1;      /* accéléromètre (INT1) */
    else if (GPIO_Pin == GPIO_PIN_6)  Link_IrqFromISR();      /* module BLE */
}

/* ---------- Format d'un point d'historique ---------- */
static void BLE_SendRecord(const FIFO_Record_t *r)
{
    char b[80];
    snprintf(b, sizeof(b), "H,%02u%02u%02u,%02u%02u%02u,%.6f,%.6f,%.1f,%.3f\n",
             r->day, r->month, r->year, r->hour, r->min, r->sec,
             r->lat_e6 / 1e6, r->lon_e6 / 1e6, r->speed_x10 / 10.0, r->dist_m / 1000.0);
    Link_SendString(b);
}

/* =====================================================================
   Tâche 1 : Bike_State
   ===================================================================== */
static void cmd_clean(char *s)
{
    size_t n = strlen(s);
    while (n > 0 && (unsigned char)s[n - 1] <= ' ') s[--n] = '\0';     /* fin : espaces, CR, LF */
    char *p = s;
    while (*p != '\0' && (unsigned char)*p <= ' ') p++;                /* début : espaces */
    if (p != s) memmove(s, p, strlen(p) + 1);
    for (char *q = s; *q; q++) if (*q >= 'a' && *q <= 'z') *q -= 32;   /* majuscules */
}

/* ---------- Gestion de l'énergie ---------- */
/* VEILLE : plus aucun point n'est stocké ni envoyé.
   - accéléromètre disponible : le GPS est coupé, c'est l'accéléromètre (INT1/PD11) qui réveille ;
   - sinon : le GPS reste allumé et la position sert à détecter le déplacement. */
static void power_veille(void)
{
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_14, GPIO_PIN_RESET);    /* LED2 éteinte */
    mode = MODE_VEILLE;
    if (Accel_IsReady())
    {
        GPS_Sleep();
        gps_asleep = true;
        printf("[PWR] VEILLE (GPS coupe, reveil par l'accelerometre)\r\n");
    }
    else
        printf("[PWR] VEILLE (GPS actif pour detecter le deplacement)\r\n");
}

static void power_wake(void)                                   /* retour en mode PRÊT */
{
    if (gps_asleep)                                            /* on sort du STOP : réveiller le GPS */
    {
        GPS_Wake();
        osDelay(500);
        gps_asleep = false;
    }
    GPS_Flush();                                               /* oublie les trames périmées */
    ref_valid = false;                                         /* la position de référence sera reprise */
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_14, GPIO_PIN_SET);       /* LED2 allumée */
    mode = MODE_PRET;
    printf("[PWR] PRET\r\n");
}

static void power_stop(void)                                   /* Stop 2, réveil UNIQUEMENT par B1 */
{
    printf("[PWR] STOP (Stop 2, GPS en backup)\r\n");
    mode = MODE_STOP;
    if (!gps_asleep) { GPS_Sleep(); gps_asleep = true; }       /* GPS coupé en STOP */
    QSPI_Flash_DeepPowerDown();
    Accel_Stop();                                              /* l'accéléromètre ne doit pas réveiller la carte */
    Btn_Interrupt = 0;
    Acc_Interrupt = 0;

    while (!Btn_Interrupt)
    {
        __disable_irq();
        if (Btn_Interrupt) { __enable_irq(); break; }          /* appui juste avant de dormir */

        HAL_SuspendTick();                                     /* tick HAL (TIM6) */
        SysTick->CTRL &= ~SysTick_CTRL_TICKINT_Msk;            /* tick FreeRTOS */
        SCB->ICSR = SCB_ICSR_PENDSTCLR_Msk;
        HAL_PWREx_EnterSTOP2Mode(PWR_STOPENTRY_WFI);           /* la carte dort ici */
        __enable_irq();                                        /* l'interruption de B1 s'exécute ici */

        SystemClock_Config();
        HAL_ResumeTick();
        SysTick->CTRL |= SysTick_CTRL_TICKINT_Msk;
    }
    QSPI_Flash_Wake();
    Accel_Start();                                             /* accéléromètre de nouveau actif */
    Acc_Interrupt = 0;
    ref_valid = false;                                         /* la position de référence sera reprise */
    power_wake();
}

static void Task_Bike_State(void *arg)
{
    (void)arg;
    last_activity = osKernelGetTickCount();

    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_14, GPIO_PIN_SET);        /* LED2 allumée : mode PRÊT */

    for (;;)
    {
        osSemaphoreAcquire(Sem0, osWaitForever);

        /* 1. Commandes reçues du téléphone */
        char cmd[32];
        if (Link_GetCommand(cmd, sizeof(cmd)))
        {
            cmd_clean(cmd);
            printf("[Bike_State] commande : '%s'\r\n", cmd);
            last_activity = osKernelGetTickCount();             /* le téléphone réveille le système */

            if      (strcmp(cmd, "H")     == 0) Request = REQ_HISTORY;
            else if (strcmp(cmd, "ACK")   == 0) Request = REQ_ACK;
            else if (strcmp(cmd, "COUNT") == 0) Request = REQ_COUNT;
            else if (strcmp(cmd, "CLEAR") == 0) Request = REQ_CLEAR;
            else if (strcmp(cmd, "STACK") == 0)
                printf("[RTOS] pile libre min (octets) : Bike=%lu GPS=%lu Mem=%lu BLE=%lu\r\n",
                       (unsigned long)osThreadGetStackSpace(th_bike), (unsigned long)osThreadGetStackSpace(th_gps),
                       (unsigned long)osThreadGetStackSpace(th_mem),  (unsigned long)osThreadGetStackSpace(th_ble));
            else if (strcmp(cmd, "ACC") == 0)
            {
                int16_t a[3];
                if (Accel_ReadXYZ(a)) printf("[ACC] x=%d y=%d z=%d mg\r\n", a[0], a[1], a[2]);
                else                  printf("[ACC] lecture impossible\r\n");
            }
            else
                printf("[Bike_State] commande inconnue\r\n");
        }

        /* 2. Bouton B1 et accéléromètre : ils ramènent en PRÊT depuis la VEILLE
              (en STOP, seul B1 réveille : voir power_stop) */
        if (Btn_Interrupt)
        {
            Btn_Interrupt = 0;
            last_activity = osKernelGetTickCount();
            if (mode != MODE_PRET) printf("[Bike_State] reveil par le bouton B1\r\n");
        }
        if (Acc_Interrupt)
        {
            Acc_Interrupt = 0;
            last_activity = osKernelGetTickCount();
            if (mode != MODE_PRET) printf("[Bike_State] mouvement detecte par l'accelerometre\r\n");
        }

        /* 3. Machine d'états PRÊT / VEILLE / STOP
              last_activity est mis à jour par : commande, B1, ou déplacement de plus de MOVE_RADIUS_M */
        uint32_t idle = osKernelGetTickCount() - last_activity;

        if (idle < T_VEILLE_MS)
        {
            if (mode != MODE_PRET) power_wake();                /* le vélo a bougé : réveil automatique */
        }
        else if (mode == MODE_PRET)
        {
            power_veille();                                     /* position inchangée depuis T_VEILLE_MS */
        }
        else if (idle >= T_STOP_MS && Request == REQ_NONE && !Link_IsConnected())
        {
            power_stop();                                       /* dort jusqu'à B1, revient en PRÊT */
            Btn_Interrupt = 0;
            last_activity = osKernelGetTickCount();
        }

        /* 4. Hors mode PRÊT : pas de cycle complet, on repasse le jeton.
              En VEILLE le GPS reste actif : on lit la position pour détecter un déplacement. */
        if (mode != MODE_PRET && Request == REQ_NONE)
        {
            if (mode == MODE_VEILLE && !gps_asleep && GPS_Process())
                motion_update(GPS_Get());
            Link_Process();
            osDelay(50);
            osSemaphoreRelease(Sem0);
            continue;
        }

        osSemaphoreRelease(Sem1);                               /* passe la main au GPS */
    }
}

/* =====================================================================
   Tâche 2 : GPS_Get_Data
   ===================================================================== */
static void Task_GPS_Get_Data(void *arg)
{
    uint32_t last_push = 0;
    (void)arg;

    for (;;)
    {
        osSemaphoreAcquire(Sem1, osWaitForever);

        if (Request != REQ_NONE)                    /* [History_Flag = 1] : pas de lecture GPS ce tour-ci */
        {
            osSemaphoreRelease(Sem2);
            continue;
        }

        /* Fournir les données : attendre une nouvelle trame RMC (1 Hz) */
        uint32_t t0 = osKernelGetTickCount();
        bool got = false;
        while (!got && (osKernelGetTickCount() - t0) < GPS_WAIT_MS)
        {
            if (GPS_Process()) got = true;
            else { Link_Process(); osDelay(20); }
        }

        if (got)
        {
            GPS_Data_t g = *GPS_Get();
            motion_update(&g);                                         /* le vélo a-t-il bougé ? */
            osMessageQueuePut(BLE_Queue, &g, 0, 0);                    /* temps réel vers le téléphone */

            if (g.fix && g.hdop > 0.0f && g.hdop <= HDOP_MAX_STORE
                && (osKernelGetTickCount() - last_push) >= STORE_PERIOD_MS)
            {
                last_push = osKernelGetTickCount();
                osMessageQueuePut(GPS_Queue, &g, 0, 0);                /* à stocker en flash */
            }
        }
        osSemaphoreRelease(Sem2);
    }
}

/* =====================================================================
   Tâche 3 : Mem_Access_Data
   ===================================================================== */
static void Task_Mem_Access_Data(void *arg)
{
    GPS_Data_t g;
    FIFO_Record_t r;
    (void)arg;

    for (;;)
    {
        osSemaphoreAcquire(Sem2, osWaitForever);

        switch (Request)
        {
        case REQ_NONE:                              /* stocker les données de GPS_Queue */
            if (osMessageQueueGet(GPS_Queue, &g, NULL, 0) == osOK)
            {
                if (FIFO_Push(&g)) printf("[Mem] stocke, en attente : %lu\r\n", (unsigned long)FIFO_Count());
                else               printf("[Mem] ERREUR d'ecriture\r\n");
            }
            break;

        case REQ_HISTORY:                           /* récupérer l'historique -> History_Queue */
            sent_count = 0;
            FIFO_RewindRead();
            while (sent_count < HIST_BATCH && FIFO_ReadNext(&r))
            {
                osMessageQueuePut(History_Queue, &r, 0, 0);
                sent_count++;
            }
            snprintf(reply, sizeof(reply), "E,%lu\n", (unsigned long)sent_count);
            break;

        case REQ_ACK:                               /* supprimer les points du dernier lot */
            snprintf(reply, sizeof(reply), "K,%lu\n", (unsigned long)FIFO_Ack(sent_count));
            sent_count = 0;
            break;

        case REQ_COUNT:
            snprintf(reply, sizeof(reply), "C,%lu\n", (unsigned long)FIFO_Count());
            break;

        case REQ_CLEAR:                             /* dure environ 5 s */
            sent_count = 0;
            if (FIFO_Format())
            {
                snprintf(reply, sizeof(reply), "K,0\n");
                printf("[Mem] CLEAR : memoire videe\r\n");
            }
            else                                    /* un effacement a échoué : on renvoie le vrai nombre de points */
            {
                snprintf(reply, sizeof(reply), "C,%lu\n", (unsigned long)FIFO_Count());
                printf("[Mem] CLEAR ECHEC : erreur d'effacement de la flash QSPI\r\n");
            }
            break;

        default:
            break;
        }
        osSemaphoreRelease(Sem3);
    }
}

/* =====================================================================
   Tâche 4 : BLE_Send_Data
   ===================================================================== */
static void Task_BLE_Send_Data(void *arg)
{
    GPS_Data_t g;
    FIFO_Record_t r;
    (void)arg;

    for (;;)
    {
        osSemaphoreAcquire(Sem3, osWaitForever);

        if (History_Flag)                           /* historique : lot de points H,... */
        {
            while (osMessageQueueGet(History_Queue, &r, NULL, 0) == osOK)
                BLE_SendRecord(&r);
        }

        if (reply[0] != '\0')                       /* réponse : C, / K, / E, */
        {
            Link_SendString(reply);
            printf("[BLE] reponse : %s\r", reply);
            reply[0] = '\0';
        }
        else if (osMessageQueueGet(BLE_Queue, &g, NULL, 0) == osOK)    /* temps réel */
        {
            if (g.fix)
            {
                Link_SendGPS(&g);
                printf("%02u/%02u/%04u %02u:%02u:%02u UTC | Lat: %.6f Lon: %.6f | V: %.1f km/h | Dist: %.3f km | Sat: %u\r\n",
                       g.day, g.month, g.year, g.hour, g.min, g.sec,
                       g.lat, g.lon, g.speed_kmh, g.distance_km, g.satellites);
            }
            else
            {
                Link_SendString("N\n");
                printf("Pas de fix GPS | Sat: %u\r\n", g.satellites);
            }
        }

        Request = REQ_NONE;
        osSemaphoreRelease(Sem0);                   /* le jeton revient à Bike_State */
    }
}

/* =====================================================================
   Création des objets
   ===================================================================== */
void BikeRTOS_Init(void)
{
    Link_Init();
    Sem0 = osSemaphoreNew(1, 1, NULL);              /* jeton initial : Bike_State démarre */
    Sem1 = osSemaphoreNew(1, 0, NULL);
    Sem2 = osSemaphoreNew(1, 0, NULL);
    Sem3 = osSemaphoreNew(1, 0, NULL);

    GPS_Queue     = osMessageQueueNew(4,  sizeof(GPS_Data_t),    NULL);
    BLE_Queue     = osMessageQueueNew(4,  sizeof(GPS_Data_t),    NULL);
    History_Queue = osMessageQueueNew(12, sizeof(FIFO_Record_t), NULL);

    const osThreadAttr_t a_bike = { .name = "Bike_State",      .stack_size = 3072, .priority = (osPriority_t)osPriorityNormal };
    const osThreadAttr_t a_gps  = { .name = "GPS_Get_Data",    .stack_size = 3072, .priority = (osPriority_t)osPriorityNormal };
    const osThreadAttr_t a_mem  = { .name = "Mem_Access_Data", .stack_size = 3072, .priority = (osPriority_t)osPriorityNormal };
    const osThreadAttr_t a_ble  = { .name = "BLE_Send_Data",   .stack_size = 3072, .priority = (osPriority_t)osPriorityNormal };

    th_bike = osThreadNew(Task_Bike_State,      NULL, &a_bike);
    th_gps  = osThreadNew(Task_GPS_Get_Data,    NULL, &a_gps);
    th_mem  = osThreadNew(Task_Mem_Access_Data, NULL, &a_mem);
    th_ble  = osThreadNew(Task_BLE_Send_Data,   NULL, &a_ble);

    if (!Sem0 || !Sem1 || !Sem2 || !Sem3 || !GPS_Queue || !BLE_Queue || !History_Queue ||
        !th_bike || !th_gps || !th_mem || !th_ble)
        printf("[RTOS] ERREUR de creation (memoire insuffisante ?)\r\n");
}
