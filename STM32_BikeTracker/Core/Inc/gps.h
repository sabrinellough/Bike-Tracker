#ifndef GPS_H
#define GPS_H

#include "main.h"
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    bool     fix;            // true si RMC status = 'A'
    uint8_t  fix_quality;    // GGA : 0 = pas de fix, 1 = GPS, 2 = DGPS
    uint8_t  satellites;     // nombre de satellites utilisés
    uint8_t  hour, min, sec; // heure UTC
    uint8_t  day, month;
    uint16_t year;
    double   lat, lon;       // degrés décimaux (S et W négatifs)
    float    speed_kmh;
    float    course_deg;
    float    altitude_m;
    float    distance_km;  // distance cumulée
    float 	 hdop;
} GPS_Data_t;

void              GPS_Init(UART_HandleTypeDef *huart);
bool              GPS_Process(void);              // true quand une nouvelle trame RMC valide est traitée
const GPS_Data_t *GPS_Get(void);
bool              GPS_ParseSentence(char *line);  // exposé pour les tests
void 			  GPS_Flush(void);   /* ignore les données reçues jusqu'ici */

void GPS_Sleep(void);   /* récepteur GPS en veille (économie d'énergie) */
void GPS_Wake(void);    /* réveil (prévoir ~0,5 s avant les premières trames) */

#endif
