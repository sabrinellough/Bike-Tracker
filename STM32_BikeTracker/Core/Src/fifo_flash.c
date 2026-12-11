#include "fifo_flash.h"
#include "qspi_flash.h"
#include <string.h>
#include <stddef.h>
#include <math.h>

_Static_assert(sizeof(FIFO_Record_t) == FIFO_REC_SIZE, "enregistrement != 32 octets");

static uint32_t head;    /* prochain emplacement libre                      */
static uint32_t tail;    /* plus ancien enregistrement non envoyé           */
static uint32_t rd;      /* curseur de lecture (pour l'envoi de l'historique) */
static uint32_t count;   /* nombre d'enregistrements non envoyés            */
static uint32_t seq;     /* prochain numéro de séquence                     */

static inline uint32_t rec_addr(uint32_t idx) { return FIFO_BASE_ADDR + idx * FIFO_REC_SIZE; }
static inline uint32_t idx_next(uint32_t idx) { return (idx + 1) % FIFO_NB_RECORDS; }

/* ---------- Outils ---------- */

static uint16_t crc16(const uint8_t *d, uint32_t len)
{
    uint16_t crc = 0xFFFF;
    while (len--) {
        crc ^= (uint16_t)(*d++) << 8;
        for (int i = 0; i < 8; i++)
            crc = (crc & 0x8000) ? (uint16_t)((crc << 1) ^ 0x1021) : (uint16_t)(crc << 1);
    }
    return crc;
}

static uint16_t rec_crc(const FIFO_Record_t *r)
{
    return crc16(&r->day, offsetof(FIFO_Record_t, crc) - offsetof(FIFO_Record_t, day));
}

static uint8_t rec_status(uint32_t idx)
{
    uint8_t s = FIFO_ST_EMPTY;
    QSPI_Flash_Read(rec_addr(idx), &s, 1);
    return s;
}

static bool rec_read(uint32_t idx, FIFO_Record_t *r)
{
    return QSPI_Flash_Read(rec_addr(idx), (uint8_t *)r, sizeof(*r));
}

static bool rec_mark_done(uint32_t idx)      /* 0xA5 -> 0x00 : seulement des 1 vers 0, sans effacement */
{
    uint8_t z = FIFO_ST_DONE;
    return QSPI_Flash_Write(rec_addr(idx), &z, 1);
}

/* Place tail sur le plus ancien enregistrement encore valide */
static void normalise_tail(void)
{
    if (count == 0) { tail = head; rd = head; return; }
    for (uint32_t k = 0; k < FIFO_NB_RECORDS; k++) {
        if (rec_status(tail) == FIFO_ST_VALID) break;
        tail = idx_next(tail);
    }
    rd = tail;
}

/* ---------- Initialisation ---------- */

bool FIFO_Format(void)
{
    for (uint32_t s = 0; s < FIFO_NB_SECTORS; s++)
        if (!QSPI_Flash_EraseSector(FIFO_BASE_ADDR + s * FIFO_SECTOR_SIZE)) return false;
    head = tail = rd = 0;
    count = 0;
    seq = 0;
    return true;
}

/* Un seul passage sur les octets d'état :
   - head  = premier "vide" précédé d'un "non vide" (frontière écrit -> libre)
   - count = nombre de 0xA5
   - tail  = premier 0xA5 rencontré en partant de head (le plus ancien) */
bool FIFO_Init(void)
{
    uint32_t cnt = 0, a5_low = UINT32_MAX, a5_after = UINT32_MAX, h = UINT32_MAX;
    bool any = false;
    uint8_t prev = rec_status(FIFO_NB_RECORDS - 1);

    for (uint32_t i = 0; i < FIFO_NB_RECORDS; i++)
    {
        uint8_t s = rec_status(i);
        if (s != FIFO_ST_EMPTY) any = true;
        if (s == FIFO_ST_EMPTY && prev != FIFO_ST_EMPTY && h == UINT32_MAX) h = i;
        if (s == FIFO_ST_VALID) {
            cnt++;
            if (a5_low == UINT32_MAX) a5_low = i;
            if (h != UINT32_MAX && a5_after == UINT32_MAX) a5_after = i;
        }
        prev = s;
    }

    seq = 0;
    if (!any) { head = tail = rd = 0; count = 0; return true; }     /* zone vierge */
    if (h == UINT32_MAX) return FIFO_Format();                      /* zone incohérente : on repart de zéro */

    head  = h;
    count = cnt;
    tail  = (a5_after != UINT32_MAX) ? a5_after : a5_low;
    if (count == 0) tail = head;
    rd = tail;

    FIFO_Record_t r;                                                /* reprise de la numérotation */
    uint32_t last = (head + FIFO_NB_RECORDS - 1) % FIFO_NB_RECORDS;
    if (rec_read(last, &r) && rec_crc(&r) == r.crc) seq = r.seq + 1;
    return true;
}

/* ---------- Écriture ---------- */

/* Avant d'écrire dans un nouveau secteur : l'effacer s'il contient d'anciennes données */
static bool sector_prepare(uint32_t sec)
{
    uint32_t first = sec * FIFO_REC_PER_SECTOR, lost = 0;
    bool dirty = false;

    for (uint32_t i = 0; i < FIFO_REC_PER_SECTOR; i++) {
        uint8_t s = rec_status(first + i);
        if (s != FIFO_ST_EMPTY) dirty = true;
        if (s == FIFO_ST_VALID) lost++;                 /* points jamais envoyés qui vont être écrasés */
    }
    if (!dirty) return true;

    bool tail_inside = (count > 0) && (tail >= first) && (tail < first + FIFO_REC_PER_SECTOR);
    if (!QSPI_Flash_EraseSector(FIFO_BASE_ADDR + sec * FIFO_SECTOR_SIZE)) return false;

    if (lost > 0) {
        count -= lost;
        if (tail_inside) tail = (first + FIFO_REC_PER_SECTOR) % FIFO_NB_RECORDS;
        normalise_tail();
    }
    return true;
}

bool FIFO_Push(const GPS_Data_t *g)
{
    if ((head % FIFO_REC_PER_SECTOR) == 0)
        if (!sector_prepare(head / FIFO_REC_PER_SECTOR)) return false;

    FIFO_Record_t r;
    memset(&r, 0xFF, sizeof(r));
    r.day = g->day;   r.month = g->month;   r.year = (uint8_t)(g->year % 100);
    r.hour = g->hour; r.min = g->min;       r.sec = g->sec;
    r.flags     = g->fix ? 1 : 0;
    r.lat_e6    = (int32_t)lround(g->lat * 1e6);
    r.lon_e6    = (int32_t)lround(g->lon * 1e6);
    r.speed_x10 = (uint16_t)lroundf(g->speed_kmh * 10.0f);
    r.dist_m    = (uint32_t)lroundf(g->distance_km * 1000.0f);
    r.seq       = seq;
    r.crc       = rec_crc(&r);
    r.status    = FIFO_ST_VALID;

    if (!QSPI_Flash_Write(rec_addr(head), (uint8_t *)&r, sizeof(r))) return false;

    if (count == 0) { tail = head; rd = head; }
    head = idx_next(head);
    seq++;
    count++;
    return true;
}

/* ---------- Lecture / suppression ---------- */

void FIFO_RewindRead(void) { rd = tail; }

bool FIFO_ReadNext(FIFO_Record_t *out)
{
    while (rd != head)
    {
        FIFO_Record_t r;
        uint32_t idx = rd;
        rd = idx_next(rd);
        if (!rec_read(idx, &r)) return false;
        if (r.status == FIFO_ST_VALID && rec_crc(&r) == r.crc) { *out = r; return true; }
    }
    return false;
}

/* Supprime (marque consommés) les n plus anciens points valides.
   Les enregistrements corrompus (coupure en pleine écriture) sont éliminés au passage. */
uint32_t FIFO_Ack(uint32_t n)
{
    uint32_t done = 0, guard = FIFO_NB_RECORDS;

    while (n > 0 && count > 0 && guard--)
    {
        FIFO_Record_t r;
        if (!rec_read(tail, &r)) break;
        bool good = (r.status == FIFO_ST_VALID) && (rec_crc(&r) == r.crc);

        if (r.status == FIFO_ST_VALID) {
            if (!rec_mark_done(tail)) break;
            count--;
        }
        tail = idx_next(tail);
        if (good) { n--; done++; }
    }
    normalise_tail();
    return done;
}

uint32_t FIFO_Count(void) { return count; }
