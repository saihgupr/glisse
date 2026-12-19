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
//   ?                       état : répond "glisse <version> paired <0|1> connected <0|1> interval <ms> bonds <n> addr <mac> adv <0|1> reason <n> restarts <n> up <s>"
//   A                       relancer l'annonce Bluetooth (rafale 20 ms pendant 30 s, sans reset USB)
//   !                       oublier les appairages (puis oublier « Glisse » dans les réglages iOS et réappairer)

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <NimBLEHIDDevice.h>
#include <Preferences.h>
#include <esp_idf_version.h>
#include <esp_task_wdt.h>

// Nom Bluetooth annoncé. Le Makefile le génère dans build-name.h
// (make upload NAME="Glisse iPad") ; sans génération, défaut : « Glisse ».
#if __has_include("build-name.h")
#include "build-name.h"
#else
#define GLISSE_BLE_NAME "Glisse"
#endif

static const char *VERSION = "0.5.1";
static const uint32_t BAUD = 115200;
static const uint8_t REPORT_MOUSE = 1;
static const uint8_t REPORT_KEYBOARD = 2;
// Intervalle de connexion demandé, en unités de 1,25 ms : 9 = 11,25 ms, 12 = 15 ms. iOS prend l'un des deux.
// Latency 0 : évite de sauter des événements de connexion et réduit les coupures supervision-timeout (520).
static const uint16_t CONN_MIN = 9, CONN_MAX = 12, CONN_LATENCY = 0, CONN_TIMEOUT = 600;
// Cadence d'annonce recommandée par Apple : 20 ms (0x20) pendant 30 s, puis 152,5 ms (0xF4).
static const uint16_t ADV_FAST_ITVL = 0x20;
static const uint16_t ADV_STEADY_ITVL = 0xF4;
static const uint32_t ADV_FAST_BURST_MS = 30000;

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
static bool advFastMode = true;
static uint32_t advBurstStart = 0;
static uint32_t advRestarts = 0;
// Le service HID a changé depuis la dernière liaison appairée : iOS garde sinon l'ancien descripteur
// en cache. On lui signale une fois (Service Changed), puis on retient hid_v dans les préférences.
static bool needServiceChanged = false;
// Les callbacks Bluetooth ne doivent jamais écrire sur le série : un Serial.println depuis
// la tâche BLE peut bloquer sur le mutex USB tenu par la boucle (et réciproquement).
// Ils déposent juste l'état ici, la boucle l'imprime.
static volatile int pendingPaired = -1;
static uint16_t connHandle = 0;
static uint32_t intervalMs = 15;

static int32_t accX = 0, accY = 0, accZ = 0, accH = 0;
static uint8_t buttons = 0, lastButtons = 0;
static uint8_t keys[8] = {0};  // mods, réservé, 6 touches
static bool keysDirty = false;
static char line[64];
static size_t lineLen = 0;

static int8_t clamp127(int32_t v) { return v > 127 ? 127 : v < -127 ? -127 : (int8_t)v; }

class Callbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer *s, NimBLEConnInfo &info) override {
    connected = true;
    connHandle = info.getConnHandle();
    connectedAt = millis();
    secAttempt = 0;
    pendingAdvFast = false;
    pendingAdvRestart = false;
    // La demande de sécurité est différée dans loop() (~300 ms) si la liaison n'est pas déjà
    // chiffrée par iOS, avec nouvelle tentative à 2,5 s et déconnexion propre à 10 s si bloquée.
  }
  void onDisconnect(NimBLEServer *s, NimBLEConnInfo &info, int reason) override {
    connected = false;
    paired = false;
    pendingPaired = 0;
    pendingConnUpdate = false;
    secAttempt = 0;
    lastDisconnectReason = reason;
    // Relance en rafale 20 ms depuis loop() pour éviter tout appel bloquant dans le callback BLE.
    pendingAdvFast = true;
  }
  void onAuthenticationComplete(NimBLEConnInfo &info) override {
    paired = info.isEncrypted();
    pendingPaired = paired ? 1 : 0;
    // Demander les paramètres de connexion avant la fin du chiffrement les fait perdre :
    // on attend l'appairage, et la boucle les demande tout de suite après.
    if (paired) pendingConnUpdate = true;
  }
};

static void sendKeyboard() {
  if (!paired) return;
  keyboardReport->setValue(keys, sizeof(keys));
  keyboardReport->notify();
}

static void releaseAll() {
  buttons = 0;
  accX = accY = accZ = accH = 0;
  memset(keys, 0, sizeof(keys));
  keysDirty = true;
}

static void handle(const char *cmd) {
  int a = 0, b = 0;
  switch (cmd[0]) {
    case 'M':
      if (sscanf(cmd + 1, "%d %d", &a, &b) == 2) { accX += a; accY += b; }
      break;
    case 'S':
      if (sscanf(cmd + 1, "%d %d", &a, &b) >= 1) { accZ += a; accH += b; }
      break;
    case 'B':
      if (sscanf(cmd + 1, "%d", &a) == 1) buttons = (uint8_t)a;
      break;
    case 'K': {
      int v[7] = {0};
      if (sscanf(cmd + 1, "%d %d %d %d %d %d %d", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6]) == 7) {
        keys[0] = (uint8_t)v[0];
        keys[1] = 0;
        for (int i = 0; i < 6; i++) keys[2 + i] = (uint8_t)v[1 + i];
        keysDirty = true;
      }
      break;
    }
    case 'R':
      releaseAll();
      break;
    case '?': {
      int adv = NimBLEDevice::getAdvertising()->isAdvertising() ? 1 : 0;
      Serial.printf("glisse %s paired %d connected %d interval %lu bonds %d addr %s adv %d reason %d restarts %lu up %lu\n",
                    VERSION, paired ? 1 : 0, connected ? 1 : 0, (unsigned long)intervalMs,
                    NimBLEDevice::getNumBonds(), NimBLEDevice::getAddress().toString().c_str(),
                    adv, lastDisconnectReason, (unsigned long)advRestarts, (unsigned long)(millis() / 1000));
      break;
    }
    case 'A':
      if (!connected) pendingAdvRestart = true;
      break;
    case '!':
      NimBLEDevice::deleteAllBonds();
      // Couper la liaison en cours : sinon l'appareil reste connecté avec un lien dont le lien est effacé,
      // et il faut débrancher le dongle pour passer à un autre appareil.
      if (connected) server->disconnect(connHandle);
      else NimBLEDevice::startAdvertising();
      Serial.println("bonds cleared");
      break;
    default:
      break;
  }
}

static void readSerial() {
  while (Serial.available()) {
    char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      if (lineLen > 0) { line[lineLen] = 0; handle(line); lineLen = 0; }
    } else if (lineLen < sizeof(line) - 1) {
      line[lineLen++] = c;
    } else {
      lineLen = 0;
    }
  }
}

// Un rapport souris par intervalle de connexion, seulement s'il y a quelque chose à dire.
static void flushMouse() {
  if (!paired) { accX = accY = accZ = accH = 0; lastButtons = buttons; return; }
  int8_t dx = clamp127(accX), dy = clamp127(accY), dz = clamp127(accZ), dh = clamp127(accH);
  if (!dx && !dy && !dz && !dh && buttons == lastButtons) return;
  uint8_t report[5] = {buttons, (uint8_t)dx, (uint8_t)dy, (uint8_t)dz, (uint8_t)dh};
  mouseReport->setValue(report, sizeof(report));
  mouseReport->notify();
  accX -= dx; accY -= dy; accZ -= dz; accH -= dh;
  lastButtons = buttons;
}

// L'intervalle réellement négocié avec l'iPhone, relu de temps en temps.
static void refreshInterval() {
  if (!connected) return;
  NimBLEConnInfo info = server->getPeerInfoByHandle(connHandle);
  uint32_t ms = (uint32_t)(info.getConnInterval() * 5 / 4);
  if (ms >= 7 && ms <= 200) intervalMs = ms;
}

void setup() {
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
  Preferences prefs;
  prefs.begin("glisse", true);
  needServiceChanged = prefs.getUChar("hid_v", 0) != 2;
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
  adv->setMinInterval(ADV_FAST_ITVL);
  adv->setMaxInterval(ADV_FAST_ITVL);
  adv->start();
  advFastMode = true;
  advBurstStart = millis();
}

static void startAdvertisingWithInterval(uint16_t itvl, bool fastMode, bool stopFirst) {
  NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
  if (stopFirst && adv->isAdvertising()) {
    adv->stop();
    delay(80);
  }
  // Une connexion peut arriver pendant delay(80) : ne pas relancer l'annonce par-dessus.
  if (connected) return;
  adv->setMinInterval(itvl);
  adv->setMaxInterval(itvl);
  adv->start();
  advFastMode = fastMode;
  if (fastMode) advBurstStart = millis();
}

void loop() {
  esp_task_wdt_reset();
  if (pendingPaired >= 0) {
    Serial.printf("paired %d\n", pendingPaired);
    pendingPaired = -1;
  }
  uint32_t now = millis();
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

  if (!connected && pendingAdvRestart) {
    pendingAdvRestart = false;
    pendingAdvFast = false;
    advRestarts++;
    startAdvertisingWithInterval(ADV_FAST_ITVL, true, true);
  } else if (!connected && pendingAdvFast) {
    pendingAdvFast = false;
    startAdvertisingWithInterval(ADV_FAST_ITVL, true, true);
  } else if (!connected && advFastMode && (now - advBurstStart >= ADV_FAST_BURST_MS)) {
    startAdvertisingWithInterval(ADV_STEADY_ITVL, false, true);
  }

  static uint32_t lastReport = 0, lastRefresh = 0;
  now = millis();
  if (now - lastReport >= intervalMs) {
    lastReport = now;
    flushMouse();
  }
  if (keysDirty) {
    keysDirty = false;
    sendKeyboard();
  }
  if (now - lastRefresh >= 1000) {
    lastRefresh = now;
    refreshInterval();
    // Hors connexion, l'annonce doit tourner ; connecté, on la coupe pour ne pas émettre pour rien.
    NimBLEAdvertising *adv = NimBLEDevice::getAdvertising();
    if (!connected && !adv->isAdvertising()) {
      startAdvertisingWithInterval(advFastMode ? ADV_FAST_ITVL : ADV_STEADY_ITVL, advFastMode, false);
    } else if (connected && adv->isAdvertising()) {
      adv->stop();
    }
  }
}
