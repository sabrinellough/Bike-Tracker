#include "qspi_flash.h"
#include <string.h>

extern QSPI_HandleTypeDef hqspi;

#define CMD_READ    0x03
#define CMD_PP      0x02
#define CMD_SE      0x20
#define CMD_WREN    0x06
#define CMD_RDSR    0x05
#define CMD_RDID    0x9F
#define CMD_RSTEN   0x66
#define CMD_RST     0x99
#define CMD_DP      0xB9
#define CMD_RDP     0xAB

#define SR_WIP      0x01          /* écriture/effacement en cours */

#define TMO_CMD     100U
#define TMO_PROG    100U          /* ms */
#define TMO_ERASE   1000U         /* ms */

static void cmd_init(QSPI_CommandTypeDef *c, uint8_t instr)
{
    memset(c, 0, sizeof(*c));
    c->Instruction       = instr;
    c->InstructionMode   = QSPI_INSTRUCTION_1_LINE;
    c->AddressMode       = QSPI_ADDRESS_NONE;
    c->AlternateByteMode = QSPI_ALTERNATE_BYTES_NONE;
    c->DataMode          = QSPI_DATA_NONE;
    c->DummyCycles       = 0;
    c->DdrMode           = QSPI_DDR_MODE_DISABLE;
    c->DdrHoldHalfCycle  = QSPI_DDR_HHC_ANALOG_DELAY;
    c->SIOOMode          = QSPI_SIOO_INST_EVERY_CMD;
}

static bool write_enable(void)
{
    QSPI_CommandTypeDef c;
    cmd_init(&c, CMD_WREN);
    return HAL_QSPI_Command(&hqspi, &c, TMO_CMD) == HAL_OK;
}

uint8_t QSPI_Flash_ReadStatus(void)
{
    QSPI_CommandTypeDef c;
    uint8_t sr = 0xFF;
    cmd_init(&c, CMD_RDSR);
    c.DataMode = QSPI_DATA_1_LINE;
    c.NbData   = 1;
    if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return 0xFF;
    if (HAL_QSPI_Receive(&hqspi, &sr, TMO_CMD) != HAL_OK) return 0xFF;
    return sr;
}

static bool wait_ready(uint32_t timeout_ms)
{
    uint32_t t0 = HAL_GetTick();
    do {
        if ((QSPI_Flash_ReadStatus() & SR_WIP) == 0) return true;
    } while ((HAL_GetTick() - t0) < timeout_ms);
    return false;
}

uint32_t QSPI_Flash_ReadID(void)
{
    QSPI_CommandTypeDef c;
    uint8_t id[3] = {0, 0, 0};
    cmd_init(&c, CMD_RDID);
    c.DataMode = QSPI_DATA_1_LINE;
    c.NbData   = 3;
    if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return 0;
    if (HAL_QSPI_Receive(&hqspi, id, TMO_CMD) != HAL_OK) return 0;
    return ((uint32_t)id[0] << 16) | ((uint32_t)id[1] << 8) | id[2];
}

bool QSPI_Flash_Init(void)
{
    QSPI_CommandTypeDef c;
    cmd_init(&c, CMD_RSTEN);  HAL_QSPI_Command(&hqspi, &c, TMO_CMD);
    cmd_init(&c, CMD_RST);    HAL_QSPI_Command(&hqspi, &c, TMO_CMD);
    HAL_Delay(2);
    return QSPI_Flash_ReadID() == 0xC22817UL;
}

bool QSPI_Flash_Read(uint32_t addr, uint8_t *buf, uint32_t len)
{
    QSPI_CommandTypeDef c;
    if (len == 0) return true;
    cmd_init(&c, CMD_READ);
    c.AddressMode = QSPI_ADDRESS_1_LINE;
    c.AddressSize = QSPI_ADDRESS_24_BITS;
    c.Address     = addr;
    c.DataMode    = QSPI_DATA_1_LINE;
    c.NbData      = len;
    if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return false;
    return HAL_QSPI_Receive(&hqspi, buf, 1000) == HAL_OK;
}

bool QSPI_Flash_Write(uint32_t addr, const uint8_t *buf, uint32_t len)
{
    QSPI_CommandTypeDef c;
    while (len > 0)
    {
        uint32_t room = QSPI_PAGE_SIZE - (addr % QSPI_PAGE_SIZE);   /* place restante dans la page */
        uint32_t n    = (len < room) ? len : room;

        if (!write_enable()) return false;

        cmd_init(&c, CMD_PP);
        c.AddressMode = QSPI_ADDRESS_1_LINE;
        c.AddressSize = QSPI_ADDRESS_24_BITS;
        c.Address     = addr;
        c.DataMode    = QSPI_DATA_1_LINE;
        c.NbData      = n;
        if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return false;
        if (HAL_QSPI_Transmit(&hqspi, (uint8_t *)buf, TMO_CMD) != HAL_OK) return false;
        if (!wait_ready(TMO_PROG)) return false;

        addr += n;  buf += n;  len -= n;
    }
    return true;
}

bool QSPI_Flash_EraseSector(uint32_t addr)
{
    QSPI_CommandTypeDef c;
    if (!write_enable()) return false;
    cmd_init(&c, CMD_SE);
    c.AddressMode = QSPI_ADDRESS_1_LINE;
    c.AddressSize = QSPI_ADDRESS_24_BITS;
    c.Address     = addr;
    if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return false;
    return wait_ready(TMO_ERASE);
}

bool QSPI_Flash_DeepPowerDown(void)
{
    QSPI_CommandTypeDef c;
    if (!wait_ready(TMO_PROG)) return false;      /* aucune écriture en cours */
    cmd_init(&c, CMD_DP);
    return HAL_QSPI_Command(&hqspi, &c, TMO_CMD) == HAL_OK;
}

bool QSPI_Flash_Wake(void)
{
    QSPI_CommandTypeDef c;
    cmd_init(&c, CMD_RDP);
    if (HAL_QSPI_Command(&hqspi, &c, TMO_CMD) != HAL_OK) return false;
    HAL_Delay(1);                                 /* temps de réveil de la flash */
    return QSPI_Flash_ReadID() == 0xC22817UL;
}
