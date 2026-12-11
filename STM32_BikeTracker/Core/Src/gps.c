#include "gps.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <math.h>

#define GPS_DMA_BUF_SIZE  1024
#define NMEA_MAX_LEN      100
#define MAX_FIELDS        20
#define MIN_MOVE_KMH      1.5f   // en dessous : on considère le vélo à l'arrêt (bruit GPS)
#define PI_D              3.14159265358979323846


//#define GPS_RAW_DEBUG
#ifdef GPS_RAW_DEBUG
extern UART_HandleTypeDef huart1;
#endif

static UART_HandleTypeDef *gps_uart;
static uint8_t  dma_buf[GPS_DMA_BUF_SIZE];
static volatile uint16_t head = 0;   // écrit par le DMA (via callback)
static uint16_t tail = 0;            // lu par GPS_Process

static char     line[NMEA_MAX_LEN];
static uint16_t line_len = 0;
static bool     in_sentence = false;

static GPS_Data_t gps;
static bool   have_prev = false;
static double prev_lat, prev_lon;

/* ---------- Réception DMA ---------- */

void GPS_Init(UART_HandleTypeDef *huart)
{
    gps_uart = huart;
    memset(&gps, 0, sizeof(gps));
    head = tail = 0;
    HAL_UARTEx_ReceiveToIdle_DMA(gps_uart, dma_buf, GPS_DMA_BUF_SIZE);
}

/* Appelé sur IDLE, demi-transfert et transfert complet.
   Size = position courante d'écriture dans le tampon circulaire. */
void HAL_UARTEx_RxEventCallback(UART_HandleTypeDef *huart, uint16_t Size)
{
    if (huart == gps_uart) {
        head = Size % GPS_DMA_BUF_SIZE;
    }
}


void HAL_UART_ErrorCallback(UART_HandleTypeDef *huart)
{
    if (huart == gps_uart) {
        head = tail = 0;
        in_sentence = false;
        HAL_UARTEx_ReceiveToIdle_DMA(gps_uart, dma_buf, GPS_DMA_BUF_SIZE);
    }
}

/* ---------- Outils NMEA ---------- */

/* Checksum = XOR de tous les caractères entre '$' et '*' */
static bool checksum_ok(const char *s)
{
    uint8_t cs = 0;
    if (*s != '$') return false;
    s++;
    while (*s && *s != '*') cs ^= (uint8_t)*s++;
    if (*s != '*') return false;
    return cs == (uint8_t)strtoul(s + 1, NULL, 16);
}

/* Découpe en place : remplace ',' et '*' par '\0'. Gère les champs vides. */
static int split_fields(char *s, char *f[], int max)
{
    int n = 0;
    f[n++] = s;
    for (; *s && n < max; s++) {
        if (*s == ',' || *s == '*') {
            *s = '\0';
            f[n++] = s + 1;
        }
    }
    return n;
}

/* ddmm.mmmm + hémisphère -> degrés décimaux */
static double nmea_to_deg(const char *v, char hemi)
{
    if (v[0] == '\0') return 0.0;
    double x   = atof(v);
    int    deg = (int)(x / 100.0);
    double d   = deg + (x - deg * 100.0) / 60.0;
    return (hemi == 'S' || hemi == 'W') ? -d : d;
}

static double haversine_km(double lat1, double lon1, double lat2, double lon2)
{
    const double R = 6371.0, rad = PI_D / 180.0;
    double dlat = (lat2 - lat1) * rad;
    double dlon = (lon2 - lon1) * rad;
    double a = sin(dlat / 2) * sin(dlat / 2) +
               cos(lat1 * rad) * cos(lat2 * rad) * sin(dlon / 2) * sin(dlon / 2);
    return 2.0 * R * asin(sqrt(a));
}

static inline uint8_t d2(const char *p) { return (uint8_t)((p[0] - '0') * 10 + (p[1] - '0')); }

/* ---------- Parsing d'une trame complète ---------- */

bool GPS_ParseSentence(char *s)
{
    char *f[MAX_FIELDS];

    if (!checksum_ok(s)) return false;
    int n = split_fields(s, f, MAX_FIELDS);
    if (n < 2 || strlen(f[0]) < 6) return false;

    const char *type = f[0] + 3;   // saute "$GP" ou "$GN"

    if (strncmp(type, "RMC", 3) == 0 && n >= 10) {
        gps.fix = (f[2][0] == 'A');

        if (strlen(f[1]) >= 6) { gps.hour = d2(f[1]); gps.min = d2(f[1] + 2); gps.sec = d2(f[1] + 4); }
        if (strlen(f[9]) >= 6) { gps.day  = d2(f[9]); gps.month = d2(f[9] + 2); gps.year = 2000 + d2(f[9] + 4); }


        if (gps.fix) {
            gps.lat        = nmea_to_deg(f[3], f[4][0]);
            gps.lon        = nmea_to_deg(f[5], f[6][0]);
            gps.speed_kmh  = (float)atof(f[7]) * 1.852f;   // nœuds -> km/h
            gps.course_deg = (float)atof(f[8]);


            if (have_prev && gps.speed_kmh >= MIN_MOVE_KMH) {
                gps.distance_km += (float)haversine_km(prev_lat, prev_lon, gps.lat, gps.lon);
            }
            prev_lat = gps.lat; prev_lon = gps.lon; have_prev = true;
        }
        return true;                       // une trame RMC = une nouvelle "époque" (1 Hz)
    }

    if (strncmp(type, "GGA", 3) == 0 && n >= 10) {
        gps.fix_quality = (uint8_t)atoi(f[6]);
        gps.satellites  = (uint8_t)atoi(f[7]);
        gps.altitude_m  = (float)atof(f[9]);
        gps.hdop = (float)atof(f[8]);      /* précision horizontale : plus petit = meilleur */
    }
    return false;
}

/* ---------- Boucle de traitement (à appeler depuis le main) ---------- */

bool GPS_Process(void)
{
    bool updated = false;
    uint16_t h = head;                     // copie unique de la valeur volatile

    while (tail != h) {
        char c = (char)dma_buf[tail];
        tail = (tail + 1) % GPS_DMA_BUF_SIZE;

#ifdef GPS_RAW_DEBUG
        HAL_UART_Transmit(&huart1, (uint8_t *)&c, 1, 10);
#endif
        if (c == '$') {
            in_sentence = true;
            line_len = 0;
            line[line_len++] = c;
        } else if (in_sentence) {
            if (c == '\r' || c == '\n') {
                line[line_len] = '\0';
                in_sentence = false;
                if (GPS_ParseSentence(line)) updated = true;
            } else if (line_len < NMEA_MAX_LEN - 1) {
                line[line_len++] = c;
            } else {
                in_sentence = false;       // ligne trop longue : on abandonne
            }
        }
    }
    return updated;
}

const GPS_Data_t *GPS_Get(void) { return &gps; }

void GPS_Flush(void)
{
    tail = head;
    in_sentence = false;
}

/* ---------- Économie d'énergie ---------- */
static void ubx_send(uint8_t cls, uint8_t id, const uint8_t *pl, uint16_t len)
{
    uint8_t buf[16];
    if (len > 8) return;
    buf[0] = 0xB5; buf[1] = 0x62; buf[2] = cls; buf[3] = id;
    buf[4] = (uint8_t)(len & 0xFF); buf[5] = (uint8_t)(len >> 8);
    memcpy(&buf[6], pl, len);
    uint8_t a = 0, b = 0;
    for (uint16_t i = 2; i < (uint16_t)(6 + len); i++) { a += buf[i]; b += a; }
    buf[6 + len] = a; buf[7 + len] = b;
    HAL_UART_Transmit(gps_uart, buf, (uint16_t)(8 + len), 100);
}

void GPS_Sleep(void)
{
    /* UBX-RXM-PMREQ : durée 0 (jusqu'au réveil), flags = mode backup */
    const uint8_t pl[8] = { 0,0,0,0,  0x02,0,0,0 };
    ubx_send(0x02, 0x41, pl, 8);
}

void GPS_Wake(void)
{
    uint8_t dummy = 0xFF;                 /* activité sur RX : réveille le module */
    HAL_UART_Transmit(gps_uart, &dummy, 1, 10);
}
