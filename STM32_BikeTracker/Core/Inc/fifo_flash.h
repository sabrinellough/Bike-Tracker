#ifndef FIFO_FLASH_H
#define FIFO_FLASH_H

#include "main.h"
#include "gps.h"
#include <stdbool.h>
#include <stdint.h>

/* Zone de la flash réservée au journal : 64 secteurs = 256 Ko = 8192 points */
#define FIFO_BASE_ADDR        0x000000UL
#define FIFO_SECTOR_SIZE      4096UL
#define FIFO_NB_SECTORS       64UL
#define FIFO_REC_SIZE         32UL
#define FIFO_REC_PER_SECTOR   (FIFO_SECTOR_SIZE / FIFO_REC_SIZE)           /* 128  */
#define FIFO_NB_RECORDS       (FIFO_NB_SECTORS * FIFO_REC_PER_SECTOR)      /* 8192 */

#define FIFO_ST_EMPTY   0xFF
#define FIFO_ST_VALID   0xA5
#define FIFO_ST_DONE    0x00

/* Un enregistrement = 32 octets (aligné : ne traverse jamais une page de 256 octets) */
typedef struct __attribute__((packed)) {
    uint8_t  status;       /* 0  : état                                   */
    uint8_t  day;          /* 1                                           */
    uint8_t  month;        /* 2                                           */
    uint8_t  year;         /* 3  : aa (ex. 26)                            */
    uint8_t  hour;         /* 4  : UTC                                    */
    uint8_t  min;          /* 5                                           */
    uint8_t  sec;          /* 6                                           */
    uint8_t  flags;        /* 7  : bit0 = fix valide                      */
    int32_t  lat_e6;       /* 8  : latitude en millionièmes de degré      */
    int32_t  lon_e6;       /* 12 : longitude en millionièmes de degré     */
    uint32_t dist_m;       /* 16 : distance cumulée en mètres             */
    uint32_t seq;          /* 20 : numéro de séquence                     */
    uint16_t speed_x10;    /* 24 : vitesse en 0,1 km/h                    */
    uint16_t crc;          /* 26 : CRC16 des octets 1 à 25                */
    uint8_t  pad[4];       /* 28 : réservé (reste à 0xFF)                 */
} FIFO_Record_t;

bool     FIFO_Init(void);                          /* scan au démarrage : retrouve head, tail, count */
bool     FIFO_Format(void);                        /* efface toute la zone (à faire au 1er usage)   */
bool     FIFO_Push(const GPS_Data_t *g);           /* ajoute un point                               */
bool     FIFO_ReadNext(FIFO_Record_t *out);        /* lit le point suivant sans le supprimer        */
void     FIFO_RewindRead(void);                    /* recommence la lecture au plus ancien          */
uint32_t FIFO_Ack(uint32_t n);                     /* marque n points comme envoyés (consommés)     */
uint32_t FIFO_Count(void);                         /* nombre de points en attente                   */

#endif
