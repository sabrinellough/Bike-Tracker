# Bike Tracker

**Tracker de vélo autonome : GPS, stockage flash, Bluetooth Low Energy, application Flutter et cloud Firebase, sur une carte STM32L475 sous FreeRTOS.**

![STM32](https://img.shields.io/badge/STM32-L475-03234B?logo=stmicroelectronics&logoColor=white)
![FreeRTOS](https://img.shields.io/badge/RTOS-FreeRTOS%20(CMSIS--RTOS%20v2)-2E7D32)
![BLE](https://img.shields.io/badge/Bluetooth-BLE%20GATT-0082FC?logo=bluetooth&logoColor=white)
![Flutter](https://img.shields.io/badge/App-Flutter-02569B?logo=flutter&logoColor=white)
![Firebase](https://img.shields.io/badge/Cloud-Firebase%20Realtime%20DB-FFCA28?logo=firebase&logoColor=black)

Une carte **B-L475E-IOT01A2** lit un GPS, enregistre les positions dans sa flash QSPI, puis les transmet en Bluetooth à une application mobile. L'application les range dans une base SQLite, les affiche sur une carte et les envoie à Firebase dès qu'une connexion Wi-Fi est disponible. La carte, de son côté, passe en veille puis en stop pour économiser l'énergie.

## Présentation

### Fonctionnalités

- **Mesures en temps réel** : position, vitesse, date et heure UTC, distance parcourue, nombre de satellites.
- **Stockage non volatil** : les points survivent aux coupures et aux resets (file FIFO en flash QSPI, protégée par CRC).
- **Transmission BLE** : trames en direct et récupération de l'historique par lots, avec acquittement.
- **Application mobile** : affichage en direct, carte OpenStreetMap, historique des trajets avec rejeu et marqueur vélo.
- **Fonctionnement hors ligne** : les points sont gardés dans SQLite sur le téléphone, puis envoyés automatiquement vers Firebase quand le Wi-Fi arrive.
- **Basse consommation** : trois modes (prêt, veille, stop) pilotés par l'activité, l'accéléromètre et le bouton B1.

### Principe : stocker puis transmettre

Trois mémoires durables sont placées en cascade. **Un point n'est supprimé d'un étage qu'après la confirmation de l'étage suivant.**

| Étage | Support | Suppression |
|---|---|---|
| Carte | flash QSPI de 8 Mo | commande `ACK`, envoyée après l'enregistrement dans SQLite |
| Téléphone | base SQLite | purge des points déjà envoyés après 60 jours |
| Cloud | Firebase Realtime Database | jamais (archive) |

## Architecture globale et protocoles de communication

### Vue d'ensemble

```mermaid
flowchart LR
    subgraph CAPTEURS["Capteurs"]
        GPS["GPS u-blox NEO-6M<br/>UART4 + DMA, NMEA 9600 bauds"]
        ACC["Accéléromètre LSM6DSL<br/>I2C2 + INT1 (PD11)"]
        BTN["Bouton B1<br/>EXTI13 (PC13)"]
    end
    subgraph CARTE["Carte B-L475E-IOT01A2 (STM32L475, FreeRTOS)"]
        RTOS["4 tâches FreeRTOS<br/>jeton de sémaphores Sem0 à Sem3"]
        FLASH[("Flash QSPI 8 Mo<br/>file FIFO de 32 octets")]
        BLE["Module BLE SPBTLE-RF<br/>SPI3 + IRQ (PE6)"]
    end
    subgraph TEL["Téléphone Android : application Flutter"]
        LIAISON["Liaison BLE<br/>flutter_blue_plus"]
        SQL[("Base SQLite")]
        UI["Carte, historique, trajets"]
    end
    CLOUD[("Firebase Realtime Database<br/>europe-west1")]

    GPS --> RTOS
    ACC --> RTOS
    BTN --> RTOS
    RTOS <-->|"QUADSPI"| FLASH
    RTOS <-->|"HCI sur SPI3"| BLE
    BLE <-->|"BLE GATT, notifications de 20 octets"| LIAISON
    LIAISON --> SQL
    SQL --> UI
    SQL -->|"Wi-Fi, HTTPS et JSON"| CLOUD
```

### Flux de données

**Capteurs et périphériques vers le STM32L475**

- **GPS u-blox NEO-6M (`GY-NEO6MV2`)** : envoie en continu des trames **NMEA** (`RMC`, `GGA`) à **9600 bauds** sur **`UART4`** (`PA0`/`PA1`), reçues par un **DMA circulaire de 1024 octets**. Les commandes d'énergie partent en binaire **UBX** (`UBX-RXM-PMREQ`, fonction `GPS_Sleep()`).
- **Accéléromètre LSM6DSL** : configuré sur **`I2C2`** (`PB10` SCL, `PB11` SDA). Sa sortie d'interruption **`INT1`** arrive sur **`PD11`** (`EXTI11`) pour signaler un mouvement. Le composant contient aussi un gyroscope, non utilisé.
- **Flash QSPI Macronix MX25R6435F (8 Mo)** : pilotée par le périphérique **`QUADSPI`** en mode une ligne, avec les commandes `0x06` (écriture autorisée), `0x02` (programmation de page), `0x20` (effacement d'un secteur de 4 Ko), `0xB9` (deep power-down) et `0xAB` (réveil).

**STM32L475 vers l'application Flutter**

- **Bluetooth Low Energy** par le module interne **`SPBTLE-RF` (`BlueNRG-MS`)** sur **`SPI3`** (`PC10` SCK, `PC11` MISO, `PC12` MOSI, `CS` sur `PD13`, `RESET` sur `PA8`, `IRQ` sur `PE6`), avec la pile **`X-CUBE-BLE1`**.
- La carte se présente sous le nom **`BikeTracker`** avec un service GATT de type **Nordic UART** : une caractéristique **RX** (écriture des commandes `COUNT`, `H`, `ACK`, `CLEAR`, `STACK`, `ACC`) et une caractéristique **TX** (notifications de **20 octets**, protocole texte ligne par ligne : `D,...`, `N`, `H,...`, `E,n`, `K,n`, `C,n`).

**Application Flutter vers le stockage local et le cloud**

- **SQLite (`sqflite`)** : stocke les points reçus, soit en direct (avec au moins 4 satellites), soit depuis l'historique `H`. La clé est l'heure en secondes, ce qui évite les doublons.
- **Firebase Realtime Database (`europe-west1`)** : dès qu'une connexion Wi-Fi est détectée (`connectivity_plus`), les points non synchronisés sont envoyés en **HTTPS / JSON** sous `trackers/bike-1/points/{heure_en_secondes}` (champs `t`, `lat`, `lon`, `speed`, `dist`), puis marqués comme envoyés en local. L'envoi est **idempotent**.

**Poste de développement**

- **`USART1` (115200 bauds)** via le **ST-LINK** : traces console et journaux d'exécution.

### Matrice des liaisons

| Liaison | Interface | Protocole et paramètres |
|---|---|---|
| GPS NEO-6M vers STM32 | `UART4` + DMA circulaire | série asynchrone 9600 bauds, 8N1 ; entrée **NMEA** (`$GPRMC`, `$GPGGA`, somme de contrôle XOR) ; sortie **UBX** (`0xB5 0x62`, classe, identifiant, longueur, charge utile, somme de contrôle) |
| LSM6DSL vers STM32 | `I2C2` + `EXTI11` | bus **I2C** (adresse 0x6A, environ 100 kHz) pour les registres ; ligne d'interruption **GPIO** (`PD11`) pour le mouvement |
| MX25R6435F vers STM32 | `QUADSPI` | commandes de flash NOR standard (pages de 256 octets, secteurs de 4 Ko), file FIFO circulaire d'enregistrements de 32 octets avec CRC-16 |
| SPBTLE-RF vers STM32 | `SPI3` + `PE6` (IRQ) + `PA8` (RESET) | transport **HCI / ACI sur SPI** (`X-CUBE-BLE1`), service **GATT** Nordic UART, protocole applicatif texte terminé par une fin de ligne |
| Téléphone vers carte | BLE 4.x | GATT, notifications de 20 octets, commandes en écriture |
| Application vers Firebase | SDK Firebase | **HTTPS / JSON** vers `europe-west1`, `trackers/bike-1/points/{secondes}` |
| STM32 vers PC | `USART1` via ST-LINK | 115200 bauds, traces `printf` |

## Matériel et brochage

| Élément | Référence | Rôle | Broches |
|---|---|---|---|
| Carte | B-L475E-IOT01A2 (STM32L475VG, Cortex-M4F, 1 Mo de flash, 128 Ko de RAM) | calcul, FreeRTOS | horloge MSI 4 MHz, sans PLL |
| GPS | u-blox NEO-6M (module GY-NEO6MV2) | position, vitesse, heure UTC | `UART4` : `PA0` (TX), `PA1` (RX) |
| Flash | Macronix MX25R6435F, 64 Mbit = 8 Mo (identifiant lu : `C2 28 17`) | stockage FIFO | `QUADSPI` (ports de la carte) |
| Bluetooth | SPBTLE-RF (BlueNRG-MS), intégré | liaison avec le téléphone | `SPI3` : `PC10`, `PC11`, `PC12` ; `PD13` (CS), `PA8` (RESET), `PE6` (IRQ) |
| Accéléromètre | LSM6DSL, intégré | détection de mouvement | `I2C2` : `PB10`, `PB11` ; `INT1` sur `PD11` |
| Console | ST-LINK (port série virtuel) | traces de débogage | `USART1` : `PB6`, `PB7` |
| Bouton | B1 | réveil manuel | `PC13` (`EXTI13`) |

Le cahier des charges prévoyait un module HM-10. Il a d'abord été remplacé par un HC-05 (Bluetooth classique), puis par le **Bluetooth interne de la carte**.

## Firmware STM32 et FreeRTOS

**Outils** : STM32CubeIDE 2.0, STM32CubeMX, bibliothèque HAL, CMSIS-RTOS v2 au-dessus de FreeRTOS, pile BLE X-CUBE-BLE1 7.1.0. La base de temps du HAL est le timer **TIM6**, car SysTick est réservé à FreeRTOS.

### Architecture FreeRTOS

![Architecture FreeRTOS du Bike Tracker](docs/images/architecture-freertos.jpeg)

```mermaid
flowchart LR
    BS["1. Bike_State<br/>états, commandes"] -->|"Sem1"| GP["2. GPS_Get_Data<br/>lecture NMEA"]
    GP -->|"Sem2"| MA["3. Mem_Access_Data<br/>file FIFO en flash"]
    MA -->|"Sem3"| BL["4. BLE_Send_Data<br/>envoi au téléphone"]
    BL -->|"Sem0 (valeur initiale 1)"| BS
    GP -.->|"GPS_Queue (4)"| MA
    GP -.->|"BLE_Queue (4)"| BL
    MA -.->|"History_Queue (12)"| BL
```

Traits pleins : le **jeton** (sémaphores). Traits pointillés : les **données** (files de messages).

### Le principe du jeton

Les quatre tâches ont la **même priorité** (normale) et une pile de **3072 octets**. Elles s'exécutent à tour de rôle : un seul jeton circule, représenté par quatre sémaphores binaires.

| Sémaphore | Valeur initiale | Obtenu par | Libéré par | Signification |
|---|---|---|---|---|
| `Sem0` | **1** | `Bike_State` | `BLE_Send_Data` (fin du tour) | début d'un tour |
| `Sem1` | 0 | `GPS_Get_Data` | `Bike_State` | l'état est traité, au GPS de lire |
| `Sem2` | 0 | `Mem_Access_Data` | `GPS_Get_Data` | le GPS est lu (ou sauté), à la mémoire |
| `Sem3` | 0 | `BLE_Send_Data` | `Mem_Access_Data` | la flash est traitée, à l'envoi BLE |

Chaque tâche suit le même modèle :

```c
for (;;) {
    osSemaphoreAcquire(Sem1, osWaitForever);   /* attend le jeton */
    /* ... travail de la tâche ... */
    osSemaphoreRelease(Sem2);                  /* passe le jeton à la suivante */
}
```

**Avantages** : une seule tâche travaille à la fois, donc aucun mutex pour la FIFO, le GPS ou la pile BLE ; l'ordre est déterministe ; pas d'inversion de priorité. **Inconvénient** : une commande du téléphone est prise en compte au tour suivant, soit environ 1 s en mode prêt.

### Rôle des tâches

| Tâche | Ressource | Rôle |
|---|---|---|
| `Bike_State` | état du système | lit les commandes du téléphone, les drapeaux de B1 et de l'accéléromètre, exécute la machine d'états prêt, veille, stop |
| `GPS_Get_Data` | `UART4` | attend une trame RMC (1 Hz), la copie dans `BLE_Queue` (temps réel) et, si le fix est bon (HDOP ≤ 10) et ≥ 900 ms après le point précédent, dans `GPS_Queue` |
| `Mem_Access_Data` | `QUADSPI` | selon la variable `Request` : stocke un point (`FIFO_Push`), lit un lot de 10 points, acquitte (`FIFO_Ack`), compte, vide (`FIFO_Format`) |
| `BLE_Send_Data` | `SPI3` (BLE) | envoie les lignes `H`, puis la réponse (`C`, `K`, `E`) ou la trame temps réel `D` (ou `N` sans fix), puis rend le jeton |

### Variable `Request` et types de tours

La variable `Request` (`REQ_NONE`, `REQ_HISTORY`, `REQ_ACK`, `REQ_COUNT`, `REQ_CLEAR`) indique ce que doivent faire les tâches pendant le tour courant.

1. **Tour normal** (mode prêt, aucune requête) : lecture du GPS (environ 1 s), stockage d'un point, envoi d'une trame `D`.
2. **Tour avec requête** (`H`, `ACK`, `COUNT`, `CLEAR`) : le GPS est sauté, la mémoire exécute la requête, le BLE envoie la réponse. `CLEAR` dure environ 5 s (effacement).
3. **Hors mode prêt** (veille, stop) : `Bike_State` ne libère pas `Sem1`. Elle attend 50 ms puis libère `Sem0` elle-même, et les trois autres tâches restent bloquées, sans consommer de processeur.

### Interruptions

Toutes les routines d'interruption sont courtes : elles lèvent un drapeau volatile et laissent le travail aux tâches.

| Source | Ligne | Effet |
|---|---|---|
| Bouton B1 | `EXTI13` | drapeau de réveil manuel |
| Accéléromètre `INT1` | `EXTI11` (`PD11`) | drapeau de mouvement |
| Module BLE | `EXTI6` (`PE6`) | lecture du paquet dans la file de la pile BLE (`Link_IrqFromISR`) |
| Réception GPS | `DMA2` canal 5 | mise à jour de l'index d'écriture du tampon |

La tâche *idle* exécute `__WFI()` : le processeur dort entre deux événements (mode Sleep).

## Stockage dans la flash QSPI

La **MX25R6435F** contient **8 388 608 octets** : 2048 secteurs de 4 Ko et des pages de 256 octets. C'est une mémoire **NOR** : une écriture ne peut faire passer un bit que de 1 à 0, et seul l'effacement d'un secteur remet tous les bits à 1 (`0xFF`).

### Enregistrement de 32 octets

Chaque point occupe exactement 32 octets (vérifié à la compilation) :

- un **octet d'état** en tête : `0xFF` vide, `0xA5` valide, `0x00` consommé ;
- date et heure (jour, mois, année sur deux chiffres, heure, minute, seconde) et indicateur de fix ;
- latitude et longitude en degrés × 10⁶ (résolution d'environ 11 cm) ;
- vitesse en dixièmes de km/h, distance cumulée en mètres ;
- numéro de séquence et **CRC-16** (polynôme `0x1021`).

Un enregistrement ne chevauche jamais deux pages (8 par page) : écrire un point est une seule programmation de page.

### File FIFO persistante

Les pointeurs `head`, `tail`, `rd` et le compteur sont en RAM. Ils sont **reconstruits au démarrage** (`FIFO_Init`) par un seul passage sur les octets d'état : la FIFO survit donc aux resets.

| Fonction | Fichier | Rôle |
|---|---|---|
| `FIFO_Push()` | `fifo_flash.c` | écrit un point ; efface d'abord le secteur suivant s'il contient d'anciennes données |
| `QSPI_Flash_Write()` | `qspi_flash.c` | écrit page par page (`0x06`, `0x02`, attente du bit WIP) |
| `FIFO_RewindRead()`, `FIFO_ReadNext()` | `fifo_flash.c` | lisent les points valides (CRC correct) |
| `FIFO_Ack(n)` | `fifo_flash.c` | **suppression logique** : écrit `0x00` sur l'octet d'état des n plus anciens points, sans effacement |
| `QSPI_Flash_EraseSector()` | `qspi_flash.c` | **effacement physique** d'un secteur de 4 Ko (`0x20`) |
| `FIFO_Format()` | `fifo_flash.c` | efface tous les secteurs de la FIFO et remet les pointeurs à zéro (commande `CLEAR`, environ 5 s) |
| `QSPI_Flash_DeepPowerDown()`, `QSPI_Flash_Wake()` | `qspi_flash.c` | deep power-down avant le stop, puis réveil |

Quand la zone est pleine, les points les plus anciens sont écrasés et comptés comme perdus. Un enregistrement incomplet (coupure d'alimentation) est reconnu par son CRC et éliminé.

### Capacité

Un secteur contient 4096 / 32 = **128 points**. Le firmware enregistre environ **un point par seconde** quand le fix est bon, soit 32 octets par seconde (environ 115 Ko par heure).

| Zone FIFO | Secteurs | Points | Durée à 1 point par seconde |
|---|---|---|---|
| 1 Mo | 256 | 32 768 | 9 h 06 |
| 2 Mo | 512 | 65 536 | 18 h 12 |
| 4 Mo | 1024 | 131 072 | 36 h 24 |
| 8 Mo (toute la puce) | 2048 | 262 144 | 72 h 49 (environ 3 jours) |

La capacité réelle est `FIFO_NB_SECTORS × 128` points (constante définie dans `fifo_flash.h`). L'endurance de la flash est de l'ordre de 100 000 cycles d'effacement par secteur (à confirmer dans la fiche technique) : avec une file circulaire, l'usure est négligeable.

## Bluetooth Low Energy

### Activation (`Link_Init()` dans `link.c`)

Appelée au début de `BikeRTOS_Init()`, avant le démarrage du noyau :

1. `hci_init()` : reset du module (`PA8`), initialisation de `SPI3` et de l'interruption `PE6`.
2. `hci_reset()` puis `getBlueNRGVersion()` : lecture de la version (matériel `0x31`, firmware `0x0730`), ce qui valide le câblage.
3. Second `hci_reset()` : l'écriture d'adresse doit être la première commande après un reset.
4. `aci_hal_write_config_data()` : adresse publique.
5. `aci_gatt_init()`, `aci_gap_init()` (rôle périphérique), nom `BikeTracker`.
6. `aci_gatt_add_serv()` et deux `aci_gatt_add_char()` : TX en notification, RX en écriture.
7. `aci_gap_set_discoverable()` : publicité `ADV_IND`, relancée après chaque déconnexion.

Aucun appairage n'est demandé : l'application se connecte directement (ne pas associer la carte dans les réglages Bluetooth d'Android).

### Service GATT

| Élément | UUID | Sens |
|---|---|---|
| Service Nordic UART | `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` | |
| RX (écriture) | `6E400002-B5A3-F393-E0A9-E50E24DCCA9E` | téléphone vers carte : commandes |
| TX (notification) | `6E400003-B5A3-F393-E0A9-E50E24DCCA9E` | carte vers téléphone : données |

Le MTU par défaut est de 23 octets : une notification porte **20 octets utiles**. Une trame de 50 caractères est donc découpée en trois notifications (`notify_chunk()`, qui appelle `aci_gatt_update_char_value()`) que l'application recolle jusqu'à la fin de ligne. Si le tampon du module est plein (code `0x64`), le firmware réessaie toutes les 5 ms pendant 300 ms au plus.

### Protocole applicatif (texte, une ligne par message)

**Commandes du téléphone** (chaque écriture est une commande, insensible à la casse) :

| Commande | Effet | Réponse |
|---|---|---|
| `COUNT` | compte les points en flash | `C,n` |
| `H` | lit les 10 plus anciens points | jusqu'à 10 lignes `H,...` puis `E,n` |
| `ACK` | supprime le dernier lot lu | `K,n` |
| `CLEAR` | vide la flash | `K,0` (ou `C,n` si l'effacement échoue) |
| `STACK`, `ACC` | diagnostic (piles FreeRTOS, accéléromètre) | affichage sur la console |

**Trames de la carte :**

```text
D,jjmmaa,hhmmss,lat,lon,vitesse_kmh,distance_km,satellites   temps réel (8 champs)
H,jjmmaa,hhmmss,lat,lon,vitesse_kmh,distance_km              historique (7 champs)
E,n   fin de lot        K,n   acquittement        C,n   compteur        N   pas de fix
```

Exemple réel : `D,281126,140350,36.863883,10.202012,7.0,0.229,4`. L'heure est en UTC (donnée GPS) ; l'application la convertit en heure locale.

### Scénario complet : du satellite à Firebase

```mermaid
sequenceDiagram
    autonumber
    participant G as GPS NEO-6M
    participant S as STM32 (4 tâches)
    participant F as Flash QSPI
    participant A as Application Flutter (BLE et SQLite)
    participant C as Firebase

    Note over G,C: A. Chaque seconde (mode PRÊT)
    G->>S: NMEA RMC et GGA (UART4 + DMA)
    S->>F: FIFO_Push (32 octets, CRC, état 0xA5)
    S-->>A: trame D (3 notifications de 20 octets)
    A->>A: INSERT dans SQLite (doublons ignorés)

    Note over G,C: B. Synchronisation BLE (bouton « Récupérer depuis la carte »)
    A->>S: H
    S->>F: lecture de 10 points
    S-->>A: 10 lignes H puis E,10
    A->>A: INSERT des 10 points dans SQLite
    A->>S: ACK
    S->>F: marque 0x00 (suppression logique)
    S-->>A: K,10

    Note over G,C: C. Wi-Fi disponible
    A->>C: lot de points (HTTPS et JSON)
    C-->>A: confirmation
    A->>A: marque les points comme envoyés
```

**Garanties contre la perte de données :**

- l'application n'envoie jamais `ACK` si le nombre de lignes reçues diffère de `n`, ou si l'enregistrement dans SQLite a échoué : les points restent sur la carte ;
- un point n'est marqué « envoyé » qu'après la confirmation de Firebase ;
- la clé de chaque point est son heure en secondes : un point reçu ou envoyé deux fois n'existe qu'une fois ;
- le CRC de la flash détecte les enregistrements corrompus.

## Basse consommation

```mermaid
stateDiagram-v2
    direction LR
    state "PRÊT : cycle complet, Sleep (WFI)" as PRET
    state "VEILLE : GPS en backup, rien stocké ni envoyé" as VEILLE
    state "STOP : Stop 2, flash en deep power-down" as STOP

    [*] --> PRET
    PRET --> VEILLE : 30 s sans activité
    VEILLE --> PRET : accéléromètre, B1 ou commande
    VEILLE --> STOP : 600 s sans activité, aucune commande, pas de téléphone connecté
    STOP --> PRET : bouton B1 uniquement
```

| Mode | Entrée | Comportement | Mode matériel | Sortie |
|---|---|---|---|---|
| **PRÊT** | démarrage, réveil | cycle complet : GPS, stockage, envoi BLE ; LED2 allumée | Sleep entre les tâches | 30 s sans activité (`T_VEILLE_MS`) |
| **VEILLE** | 30 s sans activité | plus de stockage ni d'envoi ; LED2 éteinte ; GPS en backup si l'accéléromètre répond | Sleep (`WFI`) | mouvement (accéléromètre), B1 ou commande |
| **STOP** | 600 s sans activité (`T_STOP_MS`), aucune commande, pas de téléphone connecté | GPS en backup, flash en deep power-down, accéléromètre éteint | **Stop 2** | **uniquement le bouton B1** |

Sont considérés comme une **activité** : une commande du téléphone, un appui sur B1, une interruption de l'accéléromètre et, en mode prêt, un déplacement GPS de plus de 10 m ou une vitesse d'au moins 3 km/h.

### Fonctions concernées

| Fonction | Fichier | Rôle |
|---|---|---|
| `Task_Bike_State()` | `bike_rtos.c` | compare l'inactivité aux seuils et choisit l'état |
| `power_veille()`, `power_wake()`, `power_stop()` | `bike_rtos.c` | entrent et sortent des modes |
| `motion_update()` | `bike_rtos.c` | détecte un déplacement par la position GPS |
| `vApplicationIdleHook()` | `freertos.c` | exécute `__WFI()` |
| `GPS_Sleep()`, `GPS_Wake()` | `gps.c` | mode backup du GPS (UBX) et réveil |
| `QSPI_Flash_DeepPowerDown()`, `QSPI_Flash_Wake()` | `qspi_flash.c` | économie d'énergie de la flash |
| `Accel_Init()`, `Accel_Stop()`, `Accel_Start()` | `accel.c` | accéléromètre (26 Hz, ±2 g, seuil d'environ 94 mg) |

Passage en **Stop 2** : le firmware met le GPS en backup, la flash en deep power-down, éteint l'accéléromètre et masque sa ligne d'interruption, suspend les ticks HAL et FreeRTOS, puis appelle `HAL_PWREx_EnterSTOP2Mode`. Au réveil par B1, il reconfigure l'horloge, relance les ticks et réveille la flash, l'accéléromètre et le GPS. La RAM et les registres sont conservés : le programme reprend où il s'était arrêté.

Le mode **Standby** n'est pas utilisé : il ferait perdre la RAM et la liaison BLE, pour un gain négligeable devant la consommation du ST-LINK, du module BLE et des LED.

## Application mobile Flutter

### Technologies

Flutter et Dart (Material 3) ; `flutter_blue_plus` (BLE) ; `sqflite` (SQLite) ; `connectivity_plus` (détection du Wi-Fi) ; Firebase (`firebase_core` et la base de données) ; `flutter_map` et `latlong2` (tuiles OpenStreetMap).

### Architecture en couches

| Couche | Contenu |
|---|---|
| Interface | écrans : accueil, historique, carte d'un trajet, carte en direct |
| Contrôleur | `TrackerController` (`ChangeNotifier`) : état de la liaison, dernières données, synchronisation |
| Services | interface `SerialLink` et `BleSerialLink` ; base SQLite ; service Firebase |
| Modèles | `TrackerParser` et ses messages (point GPS, pas de fix, compteur, acquittement, fin de lot) ; `Trip` et `TrackPoint` |

L'interface `SerialLink` masque le type de liaison : le passage du HC-05 au BLE n'a nécessité de changer ni le contrôleur ni les écrans.

### Navigation entre les écrans

```mermaid
flowchart TD
    ACC["Accueil"] -->|"icône historique"| HIS["Historique des trajets"]
    ACC -->|"aperçu de la carte"| LIVE["Carte en direct (plein écran)"]
    ACC -->|"bouton Connecter"| SCAN["Choix de la carte BikeTracker (scan BLE)"]
    HIS -->|"appui sur un trajet"| TRIP["Carte du trajet (rejeu)"]
```

- **Accueil** : état de la connexion BLE, vitesse en grand, statistiques (distance, satellites, latitude, longitude), aperçu de la carte, mémoire de la carte (`COUNT`, `Reset`), données du téléphone (points à envoyer, Wi-Fi, boutons de récupération et d'envoi), trames brutes.
- **Historique** : liste des trajets (date, horaires, distance, durée, vitesse moyenne).
- **Carte du trajet** : tracé coloré selon la vitesse (vert, jaune, rouge), départ, arrivée, **marqueur vélo**, curseur de **rejeu** avec l'heure et la vitesse.
- **Carte en direct** : la carte suit le vélo ; un bouton recentre la vue, un autre cadre tout le trajet.

### Trajets et tracé

- **Regroupement** : on ne garde que les points à plus de 1,5 km/h ; une pause de plus de 5 minutes sépare deux trajets ; un trajet contient au moins deux points.
- **Nettoyage** : suppression des points à moins de 2,5 m du précédent, des sauts impossibles (plus de 54 km/h entre deux points), filtre médian sur 5 points, puis deux passes de lissage.

## Cloud Firebase

**Realtime Database**, région `europe-west1` (Belgique). Structure des données :

```text
trackers / bike-1 / points / 1796726570 : { t: 1796726570000, lat: 36.861214,
                                            lon: 10.189099, speed: 0.1, dist: 0.022 }
```

| Champ | Signification |
|---|---|
| clé du nœud | heure du point en **secondes** (UTC) : un point renvoyé écrase le même nœud (envoi idempotent) |
| `t` | heure en millisecondes (UTC) |
| `lat`, `lon` | position en degrés décimaux |
| `speed` | vitesse en km/h |
| `dist` | distance cumulée en km |

Les clés ayant toutes 10 chiffres, l'ordre alphabétique est chronologique : on peut lire une période avec `orderByKey`. Un point pèse environ 100 à 150 octets, soit environ 430 Ko pour une heure de trajet.

**Règles de sécurité recommandées** (les règles de test ouvertes expirent et ne conviennent pas à un usage réel) :

```json
{
  "rules": {
    "trackers": {
      ".read": "auth != null",
      ".write": "auth != null"
    }
  }
}
```

## Installation et lancement

### Prérequis

- Carte **B-L475E-IOT01A2**, module GPS NEO-6M relié à `PA0`/`PA1` (UART4), câble USB (ST-LINK).
- **STM32CubeIDE 2.0** (pack X-CUBE-BLE1 7.1.0 installé dans CubeMX).
- Un **terminal série** (PuTTY ou autre) : 115200 bauds, 8N1.
- **Flutter** (SDK récent, Dart 3) et un téléphone **Android** avec Bluetooth LE.
- Un **projet Firebase** avec la Realtime Database et, si votre version de l'application l'utilise, l'authentification anonyme activée.

### Firmware

1. Importez le projet dans STM32CubeIDE (*File, Open Projects from File System*).
2. Vérifiez dans le fichier `.ioc` : FreeRTOS en CMSIS_V2, base de temps du HAL sur TIM6, SPI3, UART4 (DMA), I2C2, QUADSPI.
3. Compilez (*Project, Build*), puis flashez la carte.
4. Ouvrez le terminal série : vous devez voir `=== Bike Tracker FreeRTOS ===`, puis `[BLE] pret : cherchez "BikeTracker" dans nRF Connect`.

### Application mobile

```bash
cd app
flutter pub get
flutterfire configure        # génère lib/firebase_options.dart pour votre projet
flutter run
```

Permissions Android (`android/app/src/main/AndroidManifest.xml`) : `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `ACCESS_FINE_LOCATION`, `INTERNET`. `minSdk` doit valoir au moins 23.

### Utilisation

1. Placez le capteur GPS dehors, ciel dégagé, jusqu'à obtenir un fix (satellites affichés).
2. Dans l'application, appuyez sur **Connecter** et choisissez **BikeTracker** (pas de code PIN : ne l'associez pas dans les réglages Android).
3. Roulez : la vitesse, la position et le tracé s'affichent en direct.
4. Appuyez sur **Récupérer depuis la carte** pour copier la mémoire de la carte dans le téléphone (la carte supprime ensuite ses points).
5. Dès que le Wi-Fi est disponible, les points partent vers Firebase ; ouvrez l'**historique** pour revoir les trajets.

## Dépannage

| Symptôme | Cause probable et solution |
|---|---|
| Le téléphone demande un code PIN | Le module n'a pas d'appairage : annulez, puis connectez-vous depuis l'application (ou nRF Connect) |
| La carte n'apparaît pas dans le scan | Elle est déjà connectée à un autre appareil (une seule connexion à la fois) ; déconnectez nRF Connect, ou appuyez sur RESET |
| `Pas de fix GPS` | Le GPS cherche des satellites : placez le capteur dehors, ciel dégagé |
| `[BLE] ERREUR adresse (0x0C)` | L'écriture d'adresse n'est pas la première commande après un reset : vérifiez le second `hci_reset()` dans `Link_Init()` |
| `admin-restricted-operation` (Firebase) | La connexion anonyme n'est pas activée : console Firebase, Authentication, Méthode de connexion, Anonyme |
| Reset sans effet visible | Reset vide la flash de **la carte** seulement ; les points déjà copiés restent dans SQLite sur le téléphone |
| La console se fige après une commande `H` | Rafale de notifications BLE : protégez l'envoi SPI contre l'IRQ du module et bornez la durée d'envoi (voir `Link_SpiSend()` et `notify_chunk()`) |

## État d'avancement et limites

**Validé** : décodage GPS (fix, satellites, HDOP, distance) ; FIFO flash avec persistance après reset ; commandes `COUNT`, `H`, `ACK`, `CLEAR` ; tâches FreeRTOS stables ; veille et réveil par B1 ; liaison BLE interne (module détecté, publicité, connexion, notifications reçues) ; affichage en direct ; envoi des points vers Firebase.

**À valider ou à mesurer** : réveil par l'accéléromètre sur la carte réelle ; consommation dans chaque mode (ampèremètre sur le jumper IDD) ; pile libre des tâches (commande `STACK`) après l'ajout du BLE interne ; taille réelle de la zone FIFO ; débit de la synchronisation BLE (estimé à 5 à 7 points par seconde).

**Limites connues** : pas de sécurité BLE (ni appairage ni chiffrement) ; synchronisation limitée par le cycle de tâches ; envoi vers le cloud seulement quand l'application est ouverte ; dérive et sauts GPS en intérieur (atténués par le filtrage du tracé).

**Perspectives** : sécuriser le BLE et les règles Firebase ; négocier un MTU plus grand et agrandir les lots ; envoi en arrière-plan et alerte antivol ; réduire la consommation (régulateur en échelle 2, mode tickless) ; authentification, écran de paramètres et fond de carte satellite.

## Structure du dépôt

Structure proposée :

```text
bike-tracker/
├── firmware/                    projet STM32CubeIDE (gps_BikeTracker)
│   ├── Core/Inc, Core/Src/      main.c, freertos.c, bike_rtos.c, gps.c, qspi_flash.c,
│   │                            fifo_flash.c, link.c, accel.c, custom_bus.c
│   └── BlueNRG-MS/Target/       hci_tl_interface.c, bluenrg_conf.h
├── app/                         application Flutter (bike_tracker)
│   └── lib/                     main.dart, models/, screens/, services/, widgets/
├── docs/
│   └── images/
│       └── architecture-freertos.jpeg
└── README.md
```

Fichiers à ne pas versionner (`.gitignore`) : `build/`, `.dart_tool/`, `Debug/`, `Release/`, `*.elf`, `*.map`, et les fichiers de configuration propres à votre projet Firebase si vous publiez le dépôt (`android/app/google-services.json`, `lib/firebase_options.dart`).

## Auteurs et licence

- **Auteur(s)** : à compléter.
- **Licence** : à choisir (par exemple MIT) et à ajouter dans un fichier `LICENSE`.
- **Remerciements** : à compléter (encadrant, établissement).
