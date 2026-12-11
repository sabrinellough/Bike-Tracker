/* link.c : liaison BLE interne (module SPBTLE-RF / BlueNRG-MS) vers le téléphone.
 *
 * Service GATT de type "Nordic UART" (reconnu par nRF Connect, nRF Toolbox,
 * Serial Bluetooth Terminal en mode BLE) :
 *   - TX (notify) : carte  -> téléphone  (trames GPS, réponses)
 *   - RX (write)  : téléphone -> carte   (COUNT, H, ACK, CLEAR, STACK)
 */
#include "link.h"
#include <stdio.h>
#include <string.h>
#include "cmsis_os2.h"

#include "hci_tl.h"
#include "hci_tl_interface.h"
#include "bluenrg_utils.h"
#include "bluenrg_gap.h"
#include "bluenrg_gap_aci.h"
#include "bluenrg_gatt_aci.h"
#include "bluenrg_hal_aci.h"
#include "bluenrg_aci_const.h"
#include "hci_const.h"
#include "hci.h"

#ifndef BLE_STATUS_SUCCESS
#define BLE_STATUS_SUCCESS 0x00
#endif
#ifndef BLE_STATUS_INSUFFICIENT_RESOURCES
#define BLE_STATUS_INSUFFICIENT_RESOURCES 0x64
#endif

#define BLE_NAME   "BikeTracker"
#define BLE_CHUNK  20U            /* MTU par défaut 23 -> 20 octets utiles par notification */

/* Selon la version du pack, la fonction GAP s'appelle aci_gap_init ou aci_gap_init_IDB05A1 */
#ifdef GAP_PERIPHERAL_ROLE_IDB05A1
  #define BLE_GAP_INIT(a, b, c) aci_gap_init_IDB05A1(GAP_PERIPHERAL_ROLE_IDB05A1, 0, sizeof(BLE_NAME) - 1, a, b, c)
#else
  #define BLE_GAP_INIT(a, b, c) aci_gap_init(GAP_PERIPHERAL_ROLE, 0, sizeof(BLE_NAME) - 1, a, b, c)
#endif

/* UUID Nordic UART (octets en little-endian) */
static const uint8_t UUID_SVC[16] = {0x9E,0xCA,0xDC,0x24,0x0E,0xE5,0xA9,0xE0,0x93,0xF3,0xA3,0xB5,0x01,0x00,0x40,0x6E};
static const uint8_t UUID_RX [16] = {0x9E,0xCA,0xDC,0x24,0x0E,0xE5,0xA9,0xE0,0x93,0xF3,0xA3,0xB5,0x02,0x00,0x40,0x6E};
static const uint8_t UUID_TX [16] = {0x9E,0xCA,0xDC,0x24,0x0E,0xE5,0xA9,0xE0,0x93,0xF3,0xA3,0xB5,0x03,0x00,0x40,0x6E};

static volatile bool connected = false;
static volatile bool need_adv  = false;
static volatile bool ble_ok    = false;
static volatile bool cmd_ready = false;
static char     cmd_buf[32];
static uint16_t conn_handle = 0;
static uint16_t svc_handle, tx_handle, rx_handle;

#define CHK(call, msg) do { st = (call); if (st != BLE_STATUS_SUCCESS) { \
    printf("[BLE] ERREUR %s (0x%02X)\r\n", msg, (unsigned)st); return; } } while (0)

/* ---------- Publicité ---------- */
static void start_advertising(void)
{
    static const char local_name[] = { AD_TYPE_COMPLETE_LOCAL_NAME,
                                       'B','i','k','e','T','r','a','c','k','e','r' };
    tBleStatus st = aci_gap_set_discoverable(ADV_IND, 0, 0, PUBLIC_ADDR, NO_WHITE_LIST_USE,
                                             sizeof(local_name), local_name, 0, NULL, 0, 0);
    printf("[BLE] publicite %s (0x%02X)\r\n", st == BLE_STATUS_SUCCESS ? "OK" : "KO", (unsigned)st);
}

/* ---------- Callback des événements HCI (appelé par hci_user_evt_proc) ---------- */
static void hci_event_cb(void *pData)
{
    hci_uart_pckt *pkt = (hci_uart_pckt *)pData;
    if (pkt->type != HCI_EVENT_PKT) return;
    hci_event_pckt *ev = (hci_event_pckt *)pkt->data;

    switch (ev->evt)
    {
    case EVT_DISCONN_COMPLETE:
        connected = false;
        need_adv  = true;                       /* relance de la publicité hors du callback */
        printf("[BLE] deconnecte\r\n");
        break;

    case EVT_LE_META_EVENT:
    {
        evt_le_meta_event *me = (evt_le_meta_event *)ev->data;
        if (me->subevent == EVT_LE_CONN_COMPLETE)
        {
            evt_le_connection_complete *cc = (evt_le_connection_complete *)me->data;
            conn_handle = cc->handle;
            connected   = true;
            printf("[BLE] connecte\r\n");
        }
        break;
    }

    case EVT_VENDOR:
    {
        evt_blue_aci *blue = (evt_blue_aci *)ev->data;
        if (blue->ecode == EVT_BLUE_GATT_ATTRIBUTE_MODIFIED)
        {
            evt_gatt_attr_modified_IDB05A1 *a = (evt_gatt_attr_modified_IDB05A1 *)blue->data;
            if (a->attr_handle == (uint16_t)(rx_handle + 1))        /* écriture sur RX = commande */
            {
                uint8_t n = a->data_length;
                if (n > sizeof(cmd_buf) - 1) n = sizeof(cmd_buf) - 1;
                memcpy(cmd_buf, a->att_data, n);
                cmd_buf[n] = '\0';
                cmd_ready = true;
            }
            else if (a->attr_handle == (uint16_t)(tx_handle + 2))   /* CCCD de TX */
            {
                printf("[BLE] notifications %s\r\n", (a->att_data[0] & 0x01) ? "ACTIVEES" : "coupees");
            }
        }
        break;
    }
    default:
        break;
    }
}

/* ---------- Initialisation ---------- */
void Link_Init(void)
{
    static uint8_t bdaddr[6] = {0x12, 0x34, 0x00, 0xE1, 0x80, 0x03};
    uint8_t  hw = 0;
    uint16_t fw = 0;
    uint16_t gap_svc, dev_name_char, appearance_char;
    tBleStatus st;

    hci_init(hci_event_cb, NULL);                 /* reset matériel du module (PA8) + SPI3 + EXTI PE6 */
    HAL_NVIC_SetPriority(EXTI9_5_IRQn, 5, 0);     /* compatible FreeRTOS (hci_init l'avait mis à 0) */

    hci_reset();
    HAL_Delay(100);

    st = getBlueNRGVersion(&hw, &fw);
    printf("[BLE] HW=0x%02X FW=0x%04X (st=0x%02X)\r\n", hw, fw, (unsigned)st);
    if (st != BLE_STATUS_SUCCESS)
    {
        printf("[BLE] le module ne repond pas : verifier SPI3, CS PD13, RESET PA8, IRQ PE6\r\n");
        return;
    }

    hci_reset();                    /* 2e reset : l'ecriture d'adresse doit etre la 1re commande */
    HAL_Delay(100);

    CHK(aci_hal_write_config_data(CONFIG_DATA_PUBADDR_OFFSET, CONFIG_DATA_PUBADDR_LEN, bdaddr), "adresse");
    CHK(aci_gatt_init(), "gatt_init");
    CHK(BLE_GAP_INIT(&gap_svc, &dev_name_char, &appearance_char), "gap_init");
    CHK(aci_gatt_update_char_value(gap_svc, dev_name_char, 0, sizeof(BLE_NAME) - 1,
                                   (const uint8_t *)BLE_NAME), "nom");

    /* Service + 2 caractéristiques */
    CHK(aci_gatt_add_serv(UUID_TYPE_128, UUID_SVC, PRIMARY_SERVICE, 8, &svc_handle), "add_serv");
    CHK(aci_gatt_add_char(svc_handle, UUID_TYPE_128, UUID_TX, BLE_CHUNK,
                          CHAR_PROP_NOTIFY, ATTR_PERMISSION_NONE, GATT_DONT_NOTIFY_EVENTS,
                          16, 1, &tx_handle), "char TX");
    CHK(aci_gatt_add_char(svc_handle, UUID_TYPE_128, UUID_RX, BLE_CHUNK,
                          CHAR_PROP_WRITE | CHAR_PROP_WRITE_WITHOUT_RESP, ATTR_PERMISSION_NONE,
                          GATT_NOTIFY_ATTRIBUTE_WRITE, 16, 1, &rx_handle), "char RX");

    start_advertising();
    ble_ok = true;
    printf("[BLE] pret : cherchez \"%s\" dans nRF Connect\r\n", BLE_NAME);
}

/* ---------- Traitement des événements ---------- */
void Link_Process(void)
{
    if (!ble_ok) return;
    hci_user_evt_proc();
    if (need_adv)
    {
        need_adv = false;
        start_advertising();
    }
}

/* ---------- Envoi ---------- */
static bool notify_chunk(const uint8_t *p, uint8_t n)
{
    for (int i = 0; i < 100; i++)
    {
        tBleStatus st = aci_gatt_update_char_value(svc_handle, tx_handle, 0, n, p);
        if (st == BLE_STATUS_SUCCESS) return true;
        if (st != BLE_STATUS_INSUFFICIENT_RESOURCES) return false;   /* erreur réelle */
        osDelay(5);                                                  /* tampon du module plein : on patiente */
    }
    return false;
}

void Link_SendString(const char *s)
{
    if (!ble_ok || !connected || s == NULL) return;

    size_t len = strlen(s), off = 0;
    while (off < len)
    {
        uint8_t n = (uint8_t)((len - off > BLE_CHUNK) ? BLE_CHUNK : (len - off));
        if (!notify_chunk((const uint8_t *)s + off, n)) break;
        off += n;
    }
}

void Link_SendGPS(const GPS_Data_t *g)
{
    char b[96];
    snprintf(b, sizeof(b), "D,%02u%02u%02u,%02u%02u%02u,%.6f,%.6f,%.1f,%.3f,%u\n",
             (unsigned)g->day, (unsigned)g->month, (unsigned)(g->year % 100),
             (unsigned)g->hour, (unsigned)g->min, (unsigned)g->sec,
             g->lat, g->lon, g->speed_kmh, g->distance_km, (unsigned)g->satellites);
    Link_SendString(b);
}

/* ---------- Réception ---------- */
bool Link_GetCommand(char *buf, size_t size)
{
    Link_Process();
    if (!cmd_ready || size == 0) return false;
    strncpy(buf, cmd_buf, size - 1);
    buf[size - 1] = '\0';
    cmd_ready = false;
    return true;
}

bool Link_IsConnected(void) { return connected; }

/* IRQ du module (PE6) : le handler EXTI9_5 appelle HAL_GPIO_EXTI_Callback -> ici */
void Link_IrqFromISR(void)
{
    hci_tl_lowlevel_isr();
}
