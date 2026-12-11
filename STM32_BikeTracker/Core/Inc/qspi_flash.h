#ifndef QSPI_FLASH_H
#define QSPI_FLASH_H

#include "main.h"
#include <stdbool.h>
#include <stdint.h>

#define QSPI_PAGE_SIZE     256UL
#define QSPI_SECTOR_SIZE   4096UL
#define QSPI_FLASH_SIZE    0x800000UL     /* 8 Mo */

bool     QSPI_Flash_Init(void);                                        /* reset + contrôle de l'ID */
uint32_t QSPI_Flash_ReadID(void);                                      /* attendu : 0xC22817 */
uint8_t  QSPI_Flash_ReadStatus(void);
bool     QSPI_Flash_Read(uint32_t addr, uint8_t *buf, uint32_t len);
bool     QSPI_Flash_Write(uint32_t addr, const uint8_t *buf, uint32_t len);   /* gère les pages */
bool     QSPI_Flash_EraseSector(uint32_t addr);                        /* efface 4 Ko */

bool QSPI_Flash_DeepPowerDown(void);   /* flash en sommeil profond */
bool QSPI_Flash_Wake(void);            /* réveil + contrôle de l'ID */

#endif
