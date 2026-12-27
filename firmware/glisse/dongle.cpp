// Glisse : le dongle. Une souris et un clavier Bluetooth pour l'iPhone, pilotés par le Mac à travers le port
// série USB. Écrit directement sur NimBLE pour tenir la cadence : un rapport souris par intervalle de
// connexion réellement négocié (iOS accepte 11,25 à 15 ms), au lieu d'empiler des notifications.
//
// Le Mac envoie des lignes de texte :
//   M dx dy                 déplacement relatif, en unités de souris (entiers, de n'importe quelle taille)
//   S dz dh                 molette verticale et horizontale (entiers)
//   B masque                état des boutons : 1 gauche, 2 droit, 4 milieu, 8 arrière, 16 avant
//   K mods k1 k2 k3 k4 k5 k6   état du clavier : octet de modificateurs HID puis jusqu'à six codes d'usage
//   R                       tout relâcher, souris et clavier (quand le Mac reprend la main)
//   ?                       état : répond "glisse <version> paired <0|1> connected <0|1> interval <ms> bonds <n> addr <mac> adv <0|1> reason <n> restarts <n> up <s> reset <cause> drops <n> dropup <s> advfail <n> rssi <dBm> nfail <n>"
//   A                       relancer l'annonce Bluetooth, à la cadence rapide (sans reset USB)
//   !                       oublier les appairages (puis oublier « Glisse » dans les réglages iOS et réappairer)

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <NimBLEHIDDevice.h>
#include <Preferences.h>
#include <esp_idf_version.h>
#include <esp_system.h>
#include <esp_task_wdt.h>

// Nom Bluetooth annoncé. Le Makefile le génère dans build-name.h
// (make upload NAME="Glisse iPad") ; sans génération, défaut : « Glisse ».
#if __has_include("build-name.h")
#include "build-name.h"
#else
#define GLISSE_BLE_NAME "Glisse"
#endif

static const char *VERSION = "0.6.3";
static const uint32_t BAUD = 115200;
static const uint8_t REPORT_MOUSE = 1;
static const uint8_t REPORT_KEYBOARD = 2;
// Paramètres de connexion demandés à l'iPhone/iPad, en unités de 1,25 ms : 12 = 15 ms, 24 = 30 ms.
// Ce sont les bornes que demande Apple pour un accessoire Bluetooth LE (intervalle min ≥ 15 ms,
// intervalle min + 15 ms ≤ intervalle max, latence faible, timeout ≥ 2 s). Des valeurs hors de ces
// bornes (11,25–15 ms) faisaient couper la liaison par iOS peu après le chiffrement (raison 531).
// Latence 0 : évite de sauter des événements de connexion et réduit les coupures supervision-timeout (520).
static const uint16_t CONN_MIN = 12, CONN_MAX = 24, CONN_LATENCY = 0, CONN_TIMEOUT = 600;
// Garde-fous des règles d'Apple pour un accessoire Bluetooth LE : une demande hors de ces bornes
// fait qu'iOS accepte la liaison puis la coupe deux secondes après le chiffrement (raison 531).
// Unités : intervalle et latence en 1,25 ms, timeout en 10 ms.
static_assert(CONN_MIN >= 12, "intervalle mini ≥ 15 ms");
static_assert(CONN_MAX >= CONN_MIN + 12, "intervalle maxi ≥ intervalle mini + 15 ms");
static_assert((uint32_t)CONN_MAX * (CONN_LATENCY + 1) <= 1600, "intervalle maxi × (latence + 1) ≤ 2 s");
static_assert(CONN_LATENCY <= 30, "latence ≤ 30");
static_assert(CONN_TIMEOUT >= 200, "supervision timeout ≥ 2 s");
// Cadence d'annonce : 20–30 ms tant que le dongle n'est pas relié. L'ancienne cadence lente (152,5 ms)
// après 30 s faisait rater à l'iPhone sa fenêtre de scan de reconnexion : il ne revenait plus tout seul
// après une coupure. Le dongle est alimenté par l'USB, la consommation ne compte pas.
static const uint16_t ADV_MIN_ITVL = 0x20;
static const uint16_t ADV_MAX_ITVL = 0x30;

// Souris 5 boutons, X, Y, molette, défilement horizontal ; clavier standard 6 touches.
static const uint8_t REPORT_MAP[] = {
  0x05, 0x01,        // Usage Page (Generic Desktop)
  0x09, 0x02,        // Usage (Mouse)
  0xA1, 0x01,        // Collection (Application)
  0x85, REPORT_MOUSE,
  0x09, 0x01,        //   Usage (Pointer)
  0xA1, 0x00,        //   Collection (Physical)
  0x05, 0x09,        //     Usage Page (Button)
  0x19, 0x01, 0x29, 0x05,  // Usage Min 1, Max 5
  0x15, 0x00, 0x25, 0x01,  // Logical 0..1
  0x95, 0x05, 0x75, 0x01,  // 5 bits
  0x81, 0x02,        //     Input (Data, Var, Abs)
  0x95, 0x01, 0x75, 0x03,  // 3 bits de bourrage
  0x81, 0x03,        //     Input (Const)
  0x05, 0x01,        //     Usage Page (Generic Desktop)
  0x09, 0x30, 0x09, 0x31,  // X, Y
  0x15, 0x81, 0x25, 0x7F,  // -127..127
  0x75, 0x08, 0x95, 0x02,
  0x81, 0x06,        //     Input (Data, Var, Rel)
  0x09, 0x38,        //     Wheel
  0x15, 0x81, 0x25, 0x7F,
  0x75, 0x08, 0x95, 0x01,
  0x81, 0x06,
  0x05, 0x0C,        //     Usage Page (Consumer)
  0x0A, 0x38, 0x02,  //     AC Pan
  0x15, 0x81, 0x25, 0x7F,
  0x75, 0x08, 0x95, 0x01,
  0x81, 0x06,
  0xC0,              //   End Collection
  0xC0,              // End Collection

  0x05, 0x01,        // Usage Page (Generic Desktop)
  0x09, 0x06,        // Usage (Keyboard)
  0xA1, 0x01,        // Collection (Application)
  0x85, REPORT_KEYBOARD,
  0x05, 0x07,        //   Usage Page (Keyboard)
  0x19, 0xE0, 0x29, 0xE7,  // modificateurs
  0x15, 0x00, 0x25, 0x01,
  0x75, 0x01, 0x95, 0x08,
  0x81, 0x02,        //   Input (Data, Var, Abs)
  0x95, 0x01, 0x75, 0x08,
  0x81, 0x03,        //   réservé
  0x95, 0x05, 0x75, 0x01,
  0x05, 0x08,        //   Usage Page (LEDs)
  0x19, 0x01, 0x29, 0x05,
  0x91, 0x02,        //   Output (LEDs)
  0x95, 0x01, 0x75, 0x03,
  0x91, 0x03,        //   bourrage
  0x95, 0x06, 0x75, 0x08,
  0x15, 0x00, 0x26, 0xFF, 0x00,
  0x05, 0x07,
  0x19, 0x00, 0x2A, 0xFF, 0x00,
  0x81, 0x00,        //   Input (Data, Array)
  0xC0,              // End Collection
};

static NimBLEServer *server;
static NimBLEHIDDevice *hid;
static NimBLECharacteristic *mouseReport;
static NimBLECharacteristic *keyboardReport;

static volatile bool connected = false, paired = false;
static volatile bool mouseSubscribed = false, keyboardSubscribed = false;
// Dernier code de coupure Bluetooth, relu par `?` pour diagnostiquer un dongle qui ne revient pas.
static volatile int lastDisconnectReason = 0;
// La demande de paramètres de connexion attend que la liaison soit chiffrée (voir onAuthenticationComplete).
static volatile bool pendingConnUpdate = false;
// État de la sécurisation différée : évite de déclencher startSecurity() dans le callback onConnect
// (risque de course avec le chiffrement initié par iOS) et débloque une liaison coincée en clair.
static volatile uint32_t connectedAt = 0;
static volatile uint8_t secAttempt = 0;
// Demandes de relance d'annonce exécutées depuis loop() (jamais depuis les callbacks BLE).
static volatile bool pendingAdvFast = false;
static volatile bool pendingAdvRestart = false;
static uint32_t advRestarts = 0;
// Nombre d'échecs de relance d'annonce depuis le démarrage : un dongle qui dit « adv 0 » ou qui
// ne se reconnecte jamais alors que l'annonce est active mérite qu'on sache si `start()` a échoué.
static uint32_t advStartFails = 0;
// Cause du (re)démarrage de la carte, lue au boot par l'app pour distinguer un reset voulu d'un plantage.
static esp_reset_reason_t bootReset = ESP_RST_UNKNOWN;
// Dernière coupure Bluetooth gardée dans les préférences (NVS), à travers les redémarrages : l'app
// redémarre la carte pour récupérer et effaçait sinon la seule trace de ce qui avait lâché.
static volatile bool pendingDropSave = false;
static uint32_t lastDropUptime = 0;
static uint32_t dropCount = 0;
static bool dropDirty = false;
static uint32_t lastDropSaveMs = 0;
static int lastSavedDropReason = 0;
// Le service HID a changé depuis la dernière liaison appairée : iOS garde sinon l'ancien descripteur
// en cache. On lui signale une fois (Service Changed), puis on retient hid_v dans les préférences.
static bool needServiceChanged = false;
// Les callbacks Bluetooth ne doivent jamais écrire sur le série : un Serial.println depuis
// la tâche BLE peut bloquer sur le mutex USB tenu par la boucle (et réciproquement).
// Ils déposent juste l'état ici, la boucle l'imprime.
static volatile int pendingPaired = -1;
static volatile uint16_t connHandle = 0;
static volatile uint32_t connIntervalUs = 15000;
static volatile uint32_t intervalMs = 15;
static volatile int8_t connRssi = 0;
static uint32_t notifyFailures = 0;
static uint32_t lastMouseFailUs = 0;
static uint32_t lastKbdFailUs = 0;

static int32_t accX = 0, accY = 0, accZ = 0, accH = 0;
static uint8_t buttons = 0, lastButtons = 0;
static uint8_t keys[8] = {0};  // mods, réservé, 6 touches
static bool keysDirty = false;
static char line[64];
static size_t lineLen = 0;

static int8_t clamp127(int32_t v) { return v > 127 ? 127 : v < -127 ? -127 : (int8_t)v; }

static const char *resetReasonName(esp_reset_reason_t reason) {
  switch (reason) {
    case ESP_RST_POWERON: return "poweron";
    case ESP_RST_EXT: return "ext";
    case ESP_RST_SW: return "sw";
    case ESP_RST_PANIC: return "panic";
    case ESP_RST_INT_WDT: return "int_wdt";
    case ESP_RST_TASK_WDT: return "task_wdt";
    case ESP_RST_WDT: return "wdt";
    case ESP_RST_DEEPSLEEP: return "deepsleep";
    case ESP_RST_BROWNOUT: return "brownout";
    case ESP_RST_SDIO: return "sdio";
#if ESP_IDF_VERSION_MAJOR >= 5
    case ESP_RST_USB: return "usb";
    case ESP_RST_JTAG: return "jtag";
    case ESP_RST_EFUSE: return "efuse";
    case ESP_RST_PWR_GLITCH: return "pwr_glitch";
    case ESP_RST_CPU_LOCKUP: return "cpu_lockup";
#endif
    default: return "other";
  }
}

static void updateConnInterval(uint16_t rawItvl) {
  uint32_t us = (uint32_t)rawItvl * 1250u;
  if (us >= 7500u && us <= 200000u) {
    connIntervalUs = us;
    intervalMs = (us + 500u) / 1000u;
  }
}

class ReportCallbacks : public NimBLECharacteristicCallbacks {
  void onSubscribe(NimBLECharacteristic *chr, NimBLEConnInfo &info, uint16_t subValue) override {
    bool sub = (subValue & 1u) != 0;
    if (chr == mouseReport) mouseSubscribed = sub;
    else if (chr == keyboardReport) keyboardSubscribed = sub;
  }
};

class Callbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer *s, NimBLEConnInfo &info) override {
    connHandle = info.getConnHandle();
    connectedAt = millis();
    secAttempt = 0;
    connRssi = 0;
    mouseSubscribed = false;
    keyboardSubscribed = false;
    updateConnInterval(info.getConnInterval());
    pendingAdvFast = false;
    pendingAdvRestart = false;
    __sync_synchronize();
    connected = true;
    // La demande de sécurité est différée dans loop() (~300 ms) si la liaison n'est pas déjà
    // chiffrée par iOS, avec nouvelle tentative à 2,5 s et déconnexion propre à 10 s si bloquée.
  }
  void onDisconnect(NimBLEServer *s, NimBLEConnInfo &info, int reason) override {
    connected = false;
    paired = false;
    mouseSubscribed = false;
    keyboardSubscribed = false;
    __sync_synchronize();
    pendingPaired = 0;
    pendingConnUpdate = false;
    secAttempt = 0;
    connRssi = 0;
    lastDisconnectReason = reason;
    lastDropUptime = millis() / 1000;
    pendingDropSave = true;
    // Relance en rafale 20 ms depuis loop() pour éviter tout appel bloquant dans le callback BLE.
    pendingAdvFast = true;
  }
  void onAuthenticationComplete(NimBLEConnInfo &info) override {
    paired = info.isEncrypted();
    pendingPaired = paired ? 1 : 0;
    updateConnInterval(info.getConnInterval());
    // Demander les paramètres de connexion avant la fin du chiffrement les fait perdre :
    // on attend l'appairage, et la boucle les demande tout de suite après.
    if (paired) pendingConnUpdate = true;
  }
  void onConnParamsUpdate(NimBLEConnInfo &info) override {
    updateConnInterval(info.getConnInterval());
  }
};

static bool sendKeyboard() {
  if (!paired) return true;
  if (keyboardReport->notify(keys, sizeof(keys), connHandle)) return true;
  notifyFailures++;
  return false;
}

static void releaseAll() {
  buttons = 0;
  accX = accY = accZ = accH = 0;
  memset(keys, 0, sizeof(keys));
  keysDirty = true;
}

static bool parseInt(const char *&p, int &out) {
  while (*p == ' ' || *p == '\t') p++;
  if (!*p) return false;
  bool neg = false;
  if (*p == '-') { neg = true; p++; }
  else if (*p == '+') { p++; }
  if (*p < '0' || *p > '9') return false;
  int32_t val = 0;
  while (*p >= '0' && *p <= '9') {
    if (val > 1000000) return false;
    val = val * 10 + (*p - '0');
    p++;
  }
  out = neg ? -val : val;
  return true;
}

// Retourne true pour les commandes d'état discret (B, K, R) afin que readSerial() rende la main
// à loop() et laisse partir la transition BLE avant de lire une éventuelle commande suivante.
static bool handle(const char *cmd) {
  const char *p = cmd + 1;
  int a = 0, b = 0;
  switch (cmd[0]) {
    case 'M':
      if (parseInt(p, a) && parseInt(p, b)) { accX += a; accY += b; }
      return false;
    case 'S':
      if (parseInt(p, a)) {
        accZ += a;
        if (parseInt(p, b)) accH += b;
      }
      return false;
    case 'B':
      if (parseInt(p, a)) buttons = (uint8_t)a;
      return true;
    case 'K': {
      int v[7] = {0};
      bool ok = true;
      for (int i = 0; i < 7; i++) {
        if (!parseInt(p, v[i])) { ok = false; break; }
      }
      if (ok) {
        keys[0] = (uint8_t)v[0];
        keys[1] = 0;
        for (int i = 0; i < 6; i++) keys[2 + i] = (uint8_t)v[1 + i];
        keysDirty = true;
        lastKbdFailUs = 0;
      }
      return true;
    }
    case 'R':
      releaseAll();
      lastKbdFailUs = 0;
      return true;
    case '?': {
      if (connected) {
        int8_t rssi = 0;
        if (ble_gap_conn_rssi(connHandle, &rssi) == 0) connRssi = rssi;
      }
      int adv = NimBLEDevice::getAdvertising()->isAdvertising() ? 1 : 0;
      Serial.printf("glisse %s paired %d connected %d interval %lu bonds %d addr %s adv %d reason %d restarts %lu up %lu reset %s drops %lu dropup %lu advfail %lu rssi %d nfail %lu sub %d%d\n",
                    VERSION, paired ? 1 : 0, connected ? 1 : 0, (unsigned long)intervalMs,
                    NimBLEDevice::getNumBonds(), NimBLEDevice::getAddress().toString().c_str(),
                    adv, lastDisconnectReason, (unsigned long)advRestarts, (unsigned long)(millis() / 1000),
                    resetReasonName(bootReset), (unsigned long)dropCount, (unsigned long)lastDropUptime,
                    (unsigned long)advStartFails, (int)connRssi, (unsigned long)notifyFailures,
                    mouseSubscribed ? 1 : 0, keyboardSubscribed ? 1 : 0);
      return false;
    }
    case 'A':
      if (!connected) pendingAdvRestart = true;
      return false;
    case '!':
      NimBLEDevice::deleteAllBonds();
      // Couper la liaison en cours : sinon l'appareil reste connecté avec un lien dont le lien est effacé,
      // et il faut débrancher le dongle pour passer à un autre appareil.
      if (connected) server->disconnect(connHandle);
      else NimBLEDevice::startAdvertising();
      Serial.println("bonds cleared");
      return false;
    default:
      return false;
  }
}

static void readSerial() {
  while (Serial.available()) {
    char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      if (lineLen > 0) {
        line[lineLen] = 0;
        lineLen = 0;
        if (handle(line)) return;
      }
    } else if (lineLen < sizeof(line) - 1) {
      line[lineLen++] = c;
    } else {
      lineLen = 0;
    }
  }
}

// Un rapport souris par intervalle de connexion, seulement s'il y a quelque chose à dire.
// Si notify() échoue (tampons NimBLE pleins pendant des retransmissions RF), on garde le delta et
// l'état des boutons pour retenter au prochain créneau au lieu de les perdre silencieusement.
static bool flushMouse() {
  if (!paired) { accX = accY = accZ = accH = 0; lastButtons = buttons; return false; }
  int8_t dx = clamp127(accX), dy = clamp127(accY), dz = clamp127(accZ), dh = clamp127(accH);
  if (!dx && !dy && !dz && !dh && buttons == lastButtons) return false;
  uint8_t report[5] = {buttons, (uint8_t)dx, (uint8_t)dy, (uint8_t)dz, (uint8_t)dh};
  if (!mouseReport->notify(report, sizeof(report), connHandle)) {
    notifyFailures++;
    return false;
  }
  accX -= dx; accY -= dy; accZ -= dz; accH -= dh;
  lastButtons = buttons;
  return true;
}

// L'intervalle et le RSSI réellement négociés avec l'iPhone/iPad, relus de temps en temps.
static void refreshInterval() {
  if (!connected) { connRssi = 0; return; }
  NimBLEConnInfo info = server->getPeerInfoByHandle(connHandle);
  updateConnInterval(info.getConnInterval());
  int8_t rssi = 0;
  if (ble_gap_conn_rssi(connHandle, &rssi) == 0) connRssi = rssi;
}

void setup() {
  Serial.setRxBufferSize(1024);
  Serial.begin(BAUD);
  // Si la boucle se bloque (série USB sans hôte qui lit, pile Bluetooth coincée), la carte
  // redémarre toute seule au lieu d'attendre qu'on la débranche. Les liens sont gardés.
#if ESP_IDF_VERSION_MAJOR >= 5
  esp_task_wdt_config_t wdtConfig = {};
  wdtConfig.timeout_ms = 5000;
  wdtConfig.idle_core_mask = 0;
  wdtConfig.trigger_panic = true;
  esp_task_wdt_init(&wdtConfig);
#else
  esp_task_wdt_init(5000, true);
#endif
  esp_task_wdt_add(NULL);
  bootReset = esp_reset_reason();
  Preferences prefs;
  prefs.begin("glisse", true);
  needServiceChanged = prefs.getUChar("hid_v", 0) != 2;
  // La dernière coupure Bluetooth survit au redémarrage de la carte : l'app la redémarre pour
  // récupérer, et effaçait jusqu'ici la seule trace de ce qui avait lâché. Après une coupure de
  // courant, l'heure de coupure d'avant ne veut plus rien dire : on la garde telle quelle, c'est
  // l'uptime qui montre qu'elle précède ce démarrage.
  if (bootReset != ESP_RST_POWERON) {
    lastDisconnectReason = prefs.getInt("drop_reason", 0);
    lastSavedDropReason = lastDisconnectReason;
    lastDropUptime = prefs.getUInt("drop_up", 0);
    dropCount = prefs.getUInt("drops", 0);
  }
  prefs.end();

  NimBLEDevice::init(GLISSE_BLE_NAME);
  NimBLEDevice::setPower(9);
  NimBLEDevice::setSecurityAuth(true, false, true);  // lien chiffré et mémorisé, sans code
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);
  NimBLEDevice::setSecurityInitKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);
  NimBLEDevice::setSecurityRespKey(BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID);

  server = NimBLEDevice::createServer();
  // On reprend l'annonce nous-mêmes (voir onDisconnect et la boucle), en vérifiant qu'elle est
  // vraiment arrêtée : NimBLE n'a pas à la relancer de son côté pendant la coupure.
  server->advertiseOnDisconnect(false);
  server->setCallbacks(new Callbacks());
  hid = new NimBLEHIDDevice(server);
  hid->setManufacturer("Glisse");
  hid->setPnp(0x02, 0xE502, 0xA111, 0x0002);
  hid->setHidInfo(0x00, 0x03);  // RemoteWake | NormallyConnectable
  hid->setReportMap((uint8_t *)REPORT_MAP, sizeof(REPORT_MAP));
  mouseReport = hid->getInputReport(REPORT_MOUSE);
  keyboardReport = hid->getInputReport(REPORT_KEYBOARD);
  static ReportCallbacks reportCallbacks;
  uint8_t zeroMouse[5] = {0};
  mouseReport->setValue(zeroMouse, sizeof(zeroMouse));
  mouseReport->setCallbacks(&reportCallbacks);
  uint8_t zeroKeys[8] = {0};
  keyboardReport->setValue(zeroKeys, sizeof(zeroKeys));
  keyboardReport->setCallbacks(&reportCallbacks);
  hid->getOutputReport(REPORT_KEYBOARD);  // les LED du clavier, pour que le descripteur soit complet
  hid->setBatteryLevel(100);
  server->start();

  NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
  // Le nom, le type HID, l'UUID batterie (0x180F) et le drapeau BLE-only sont placés dans l'annonce
  // principale : un appareil jamais appairé peut ignorer la réponse de scan, et BREDR_UNSUP évite
  // qu'iPadOS tente du Bluetooth classique sur cette adresse publique. Total <= 28 octets (limite 31).
  NimBLEAdvertisementData advData;
  advData.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
  advData.setAppearance(0x03C2);  // souris
  advData.addServiceUUID(hid->getHidService()->getUUID());
  advData.addServiceUUID(hid->getBatteryService()->getUUID());
  advData.setName(GLISSE_BLE_NAME);
  adv->setAdvertisementData(advData);
  adv->enableScanResponse(true);
  NimBLEAdvertisementData scanResp;
  scanResp.setPreferredParams(CONN_MIN, CONN_MAX);
  adv->setScanResponseData(scanResp);
  adv->setMinInterval(ADV_MIN_ITVL);
  adv->setMaxInterval(ADV_MAX_ITVL);
  if (!adv->start()) advStartFails++;
}

/// (Re)lancer l'annonce, à la cadence rapide qui donne à l'iPhone le plus de chances de nous
/// retrouver. Arrêt puis redémarrage : NimBLE garde sinon les anciens paramètres d'annonce.
static void startAdvertising() {
  NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
  if (adv->isAdvertising()) {
    adv->stop();
    delay(80);
  }
  // Une connexion peut arriver pendant delay(80) : ne pas relancer l'annonce par-dessus.
  if (connected) return;
  adv->setMinInterval(ADV_MIN_ITVL);
  adv->setMaxInterval(ADV_MAX_ITVL);
  if (!adv->start()) advStartFails++;
}

static void serviceAdvertising() {
  if (connected) return;
  if (pendingAdvRestart) {
    pendingAdvRestart = false;
    pendingAdvFast = false;
    advRestarts++;
    startAdvertising();
  } else if (pendingAdvFast) {
    pendingAdvFast = false;
    startAdvertising();
  }
}

void loop() {
  esp_task_wdt_reset();
  if (pendingPaired >= 0) {
    Serial.printf("paired %d\n", pendingPaired);
    pendingPaired = -1;
  }
  serviceAdvertising();
  if (pendingDropSave) {
    pendingDropSave = false;
    dropCount++;
    dropDirty = true;
  }
  uint32_t now = millis();
  if (dropDirty && !connected &&
      (lastDisconnectReason != lastSavedDropReason || lastDropSaveMs == 0 || (uint32_t)(now - lastDropSaveMs) >= 30000u)) {
    dropDirty = false;
    lastDropSaveMs = now;
    lastSavedDropReason = lastDisconnectReason;
    Preferences prefs;
    prefs.begin("glisse", false);
    prefs.putInt("drop_reason", lastDisconnectReason);
    prefs.putUInt("drop_up", lastDropUptime);
    prefs.putUInt("drops", dropCount);
    prefs.end();
  }
  if (connected && !paired) {
    uint32_t elapsed = now - connectedAt;
    if (secAttempt == 0 && elapsed >= 300) {
      secAttempt = 1;
      NimBLEConnInfo info = server->getPeerInfoByHandle(connHandle);
      if (info.isEncrypted()) {
        paired = true;
        pendingPaired = 1;
        pendingConnUpdate = true;
      } else {
        NimBLEDevice::startSecurity(connHandle);
      }
    } else if (secAttempt == 1 && elapsed >= 2500) {
      secAttempt = 2;
      NimBLEConnInfo info = server->getPeerInfoByHandle(connHandle);
      if (info.isEncrypted()) {
        paired = true;
        pendingPaired = 1;
        pendingConnUpdate = true;
      } else {
        NimBLEDevice::startSecurity(connHandle);
      }
    } else if (secAttempt == 2 && elapsed >= 10000) {
      secAttempt = 3;
      NimBLEConnInfo info = server->getPeerInfoByHandle(connHandle);
      if (!info.isEncrypted()) server->disconnect(connHandle);
    }
  }
  if (pendingConnUpdate && connected && paired) {
    pendingConnUpdate = false;
    server->updateConnParams(connHandle, CONN_MIN, CONN_MAX, CONN_LATENCY, CONN_TIMEOUT);
    if (needServiceChanged) {
      server->sendServiceChangedIndication();
      Preferences prefs;
      prefs.begin("glisse", false);
      prefs.putUChar("hid_v", 2);
      prefs.end();
      needServiceChanged = false;
    }
  }
  readSerial();
  serviceAdvertising();

  static uint32_t lastReportUs = 0, lastRefresh = 0;
  static bool mouseIdle = true;
  uint32_t nowUs = micros();
  uint32_t itvlUs = connIntervalUs;
  if (itvlUs < 7500u) itvlUs = 7500u;
  if (!paired) {
    accX = accY = accZ = accH = 0;
    lastButtons = buttons;
    lastMouseFailUs = 0;
    mouseIdle = true;
  } else {
    bool hasMouseData = accX || accY || accZ || accH || (buttons != lastButtons);
    if (!hasMouseData) {
      if (!mouseIdle && (uint32_t)(nowUs - lastReportUs) >= itvlUs) {
        mouseIdle = true;
      }
    } else {
      uint32_t elapsedUs = (uint32_t)(nowUs - lastReportUs);
      bool mouseRetryBlocked = lastMouseFailUs != 0 && (uint32_t)(nowUs - lastMouseFailUs) < itvlUs;
      bool buttonChanged = buttons != lastButtons;
      if (!mouseRetryBlocked && (mouseIdle || buttonChanged || elapsedUs >= itvlUs)) {
        if (flushMouse()) {
          lastMouseFailUs = 0;
          if (mouseIdle || buttonChanged || elapsedUs >= itvlUs * 2u) {
            lastReportUs = nowUs;
          } else {
            lastReportUs += itvlUs;
          }
          mouseIdle = false;
        } else {
          // notify() a échoué : attendre le prochain intervalle avant de retenter, même pour un clic.
          lastMouseFailUs = nowUs ? nowUs : 1u;
          lastReportUs = nowUs;
          mouseIdle = false;
        }
      }
    }
  }
  if (keysDirty) {
    if (lastKbdFailUs == 0 || (uint32_t)(nowUs - lastKbdFailUs) >= 5000u) {
      if (sendKeyboard()) {
        keysDirty = false;
        lastKbdFailUs = 0;
      } else {
        lastKbdFailUs = nowUs ? nowUs : 1u;
      }
    }
  }
  now = millis();
  if (now - lastRefresh >= 1000) {
    lastRefresh = now;
    refreshInterval();
    // Hors connexion, l'annonce doit tourner ; connecté, on la coupe pour ne pas émettre pour rien.
    NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
    if (!connected && !adv->isAdvertising()) {
      startAdvertising();
    } else if (connected && adv->isAdvertising()) {
      adv->stop();
    }
  }
}
