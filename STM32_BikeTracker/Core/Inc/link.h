#ifndef LINK_H
#define LINK_H

#include <stdbool.h>
#include <stddef.h>
#include "gps.h"          /* GPS_Data_t */

void Link_Init(void);                              /* init du module BLE + service GATT + publicité */
void Link_Process(void);                           /* traite les événements BLE (à appeler souvent) */
void Link_SendString(const char *s);               /* envoie un texte au téléphone (notifications) */
void Link_SendGPS(const GPS_Data_t *g);            /* envoie une trame D,... */
bool Link_GetCommand(char *buf, size_t size);      /* commande reçue du téléphone (COUNT, H, ACK...) */
bool Link_IsConnected(void);
void Link_IrqFromISR(void);                        /* appelé par l'EXTI de PE6 (IRQ du module BLE) */

#endif
