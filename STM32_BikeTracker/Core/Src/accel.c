/* accel.c : accéléromètre LSM6DSL de la carte B-L475E-IOT01A2
 *
 * Bus     : I2C2 (PB10 = SCL, PB11 = SDA), adresse 7 bits 0x6A
 * Sortie  : INT1 -> PD11 (interruption externe EXTI11)
 *
 * Principe : le capteur mesure en permanence à basse fréquence (26 Hz) et lève INT1
 * quand l'accélération (gravité retirée par un filtre) dépasse un seuil. Il consomme
 * très peu : le STM32 et le GPS peuvent dormir pendant ce temps.
 */
#include "accel.h"
#include "stm32l4xx_hal.h"
#include <stdio.h>

extern I2C_HandleTypeDef hi2c2;

#define LSM6DSL_ADDR     (0x6A << 1)

#define REG_WHO_AM_I     0x0F
#define REG_CTRL1_XL     0x10
#define REG_CTRL3_C      0x12
#define REG_CTRL6_C      0x15
#define REG_WAKE_UP_SRC  0x1B
#define REG_OUTX_L_XL    0x28
#define REG_TAP_CFG      0x58
#define REG_WAKE_UP_THS  0x5B
#define REG_WAKE_UP_DUR  0x5C
#define REG_MD1_CFG      0x5E

#define WHO_AM_I_VALUE   0x6A

/* Seuil de détection : ACCEL_WAKE_THS x 31,25 mg (échelle ±2 g).
   3 -> environ 94 mg. Augmenter si la carte se réveille toute seule (vibrations, vent). */
#ifndef ACCEL_WAKE_THS
#define ACCEL_WAKE_THS   3
#endif

static bool ready = false;

static bool reg_write(uint8_t reg, uint8_t val)
{
    return HAL_I2C_Mem_Write(&hi2c2, LSM6DSL_ADDR, reg, I2C_MEMADD_SIZE_8BIT, &val, 1, 50) == HAL_OK;
}

static bool reg_read(uint8_t reg, uint8_t *buf, uint16_t n)
{
    return HAL_I2C_Mem_Read(&hi2c2, LSM6DSL_ADDR, reg, I2C_MEMADD_SIZE_8BIT, buf, n, 50) == HAL_OK;
}

bool Accel_Init(void)
{
    uint8_t id = 0;
    ready = false;

    if (!reg_read(REG_WHO_AM_I, &id, 1) || id != WHO_AM_I_VALUE)
    {
        printf("[ACC] LSM6DSL absent ou ne repond pas (WHO_AM_I=0x%02X)\r\n", id);
        return false;
    }

    reg_write(REG_CTRL3_C, 0x01);                 /* reset logiciel du capteur */
    HAL_Delay(20);

    bool ok = true;
    ok &= reg_write(REG_CTRL3_C, 0x44);           /* BDU + incrément automatique d'adresse */
    ok &= reg_write(REG_CTRL1_XL, 0x20);          /* accéléromètre 26 Hz, +-2 g */
    ok &= reg_write(REG_CTRL6_C, 0x10);           /* mode basse consommation */
    ok &= reg_write(REG_TAP_CFG, 0x90);           /* interruptions + filtre qui retire la gravité (valeur de la note ST AN5040) */
    ok &= reg_write(REG_WAKE_UP_DUR, 0x00);
    ok &= reg_write(REG_WAKE_UP_THS, ACCEL_WAKE_THS & 0x3F);
    ok &= reg_write(REG_MD1_CFG, 0x20);           /* événement "wake-up" envoyé sur INT1 */
    if (!ok)
    {
        printf("[ACC] erreur de configuration I2C\r\n");
        return false;
    }

    uint8_t src;
    reg_read(REG_WAKE_UP_SRC, &src, 1);           /* efface un éventuel événement en attente */

    /* PD11 = INT1 en interruption sur front montant.
       L'interruption EXTI15_10 est déjà activée (bouton B1). */
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOD_CLK_ENABLE();
    g.Pin  = GPIO_PIN_11;
    g.Mode = GPIO_MODE_IT_RISING;
    g.Pull = GPIO_PULLDOWN;
    HAL_GPIO_Init(GPIOD, &g);
    __HAL_GPIO_EXTI_CLEAR_IT(GPIO_PIN_11);

    ready = true;

    int16_t a[3];
    if (Accel_ReadXYZ(a))
        printf("[ACC] pret : x=%d y=%d z=%d mg (a plat, z doit valoir environ 1000)\r\n", a[0], a[1], a[2]);
    return true;
}

bool Accel_IsReady(void) { return ready; }

void Accel_Stop(void)
{
    if (!ready) return;
    EXTI->IMR1 &= ~(1UL << 11);              /* ligne EXTI11 masquée : PD11 ne réveille plus le STM32 */
    reg_write(REG_CTRL1_XL, 0x00);           /* accéléromètre éteint (power-down) */
}

void Accel_Start(void)
{
    if (!ready) return;
    reg_write(REG_CTRL1_XL, 0x20);           /* 26 Hz, +-2 g : les autres réglages sont conservés */
    uint8_t src;
    reg_read(REG_WAKE_UP_SRC, &src, 1);      /* efface un événement parasite (mise en route du filtre) */
    __HAL_GPIO_EXTI_CLEAR_IT(GPIO_PIN_11);
    EXTI->IMR1 |= (1UL << 11);               /* ligne EXTI11 de nouveau active */
}

bool Accel_ReadXYZ(int16_t mg[3])
{
    uint8_t raw[6];
    if (!reg_read(REG_OUTX_L_XL, raw, 6)) return false;
    for (int i = 0; i < 3; i++)
    {
        int16_t v = (int16_t)((raw[2 * i + 1] << 8) | raw[2 * i]);
        mg[i] = (int16_t)(((int32_t)v * 61) / 1000);   /* 0,061 mg par LSB en +-2 g */
    }
    return true;
}
