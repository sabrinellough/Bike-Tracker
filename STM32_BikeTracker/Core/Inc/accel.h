#ifndef ACCEL_H
#define ACCEL_H

#include <stdbool.h>
#include <stdint.h>

/* Configure le LSM6DSL (accéléromètre de la carte B-L475E-IOT01A2) :
   détection de mouvement envoyée sur INT1 = PD11 (interruption EXTI11).
   Retourne false si le capteur ne répond pas. */
bool Accel_Init(void);

bool Accel_IsReady(void);

/* Mode STOP : l'accéléromètre est éteint et la ligne PD11 masquée,
   il ne peut donc plus réveiller la carte (seul B1 le peut). */
void Accel_Stop(void);

/* Sortie du STOP : accéléromètre rallumé, interruption PD11 de nouveau active. */
void Accel_Start(void);

/* Lecture instantanée des 3 axes en mg (milli-g). Sert au test : à plat, z vaut environ 1000. */
bool Accel_ReadXYZ(int16_t mg[3]);

#endif /* ACCEL_H */
