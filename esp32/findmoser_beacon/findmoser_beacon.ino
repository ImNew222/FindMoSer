/*
 * ═══════════════════════════════════════════════════════════════
 *  FindMoSer BLE Beacon — ESP32-C3 + 0.96" OLED Display
 *  Cebu Eastern College — Proximity attendance beacon
 * ═══════════════════════════════════════════════════════════════
 *
 *  Features:
 *  - Advertises FindMoSer_<RoomId> plus a rotating proximity code
 *    (changes every 30 s) that the Cloud Function verifies
 *  - Syncs its clock from NTP over Wi-Fi at boot and every 6 hours;
 *    Wi-Fi is switched off between syncs
 *  - 0.96" I2C OLED: room name, uptime and code/clock status
 *
 *  WIRING (I2C OLED to ESP32-C3):
 *  ──────────────────────────────
 *  OLED VCC  →  3.3V
 *  OLED GND  →  GND
 *  OLED SDA  →  GPIO 4
 *  OLED SCL  →  GPIO 5
 *
 *  LIBRARIES NEEDED (install via Arduino Library Manager):
 *  ──────────────────────────────────────────────────────
 *  1. "Adafruit SSD1306" by Adafruit
 *  2. "Adafruit GFX Library" by Adafruit
 *
 *  PER-ROOM SETUP: edit beacon_config.h (never edit this file per room).
 *
 * ═══════════════════════════════════════════════════════════════
 */

#include <Wire.h>
#include <esp_arduino_version.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>
#if ESP_ARDUINO_VERSION_MAJOR >= 4
#include <BLE.h>
#else
#include <BLEDevice.h>
#include <BLEUtils.h>
#include <BLEServer.h>
#endif
#include <WiFi.h>
#include <time.h>
#include <esp_sntp.h>
#if ESP_ARDUINO_VERSION_MAJOR >= 4
#include <psa/crypto.h>
#else
#include <mbedtls/md.h>
#endif

// Per-room settings (room ID, secret key, Wi-Fi) live in beacon_config.h,
// which is git-ignored. Copy beacon_config.example.h and fill it in with the
// output of `npm run provision-beacon -- <RoomId>` (see esp32/README.md).
#if __has_include("beacon_config.h")
#include "beacon_config.h"
#else
#error "Missing beacon_config.h: copy beacon_config.example.h to beacon_config.h and fill it in."
#endif

// ─── OLED Configuration ───
#define SCREEN_WIDTH  128
#define SCREEN_HEIGHT 64
#define OLED_RESET    -1      // No reset pin
#define SCREEN_ADDR   0x3C    // I2C address (try 0x3D if not working)
#define SDA_PIN       4       // ESP32-C3 I2C SDA
#define SCL_PIN       5       // ESP32-C3 I2C SCL

// ─── BLE Configuration ───
#define BEACON_NAME     "FindMoSer_" BEACON_ROOM_ID
#define ADV_INTERVAL_MS 500

// ─── Rotating proximity code ───
// Every CODE_STEP_SEC the beacon advertises
//   HMAC-SHA256(key, "FMS1" | roomId | counter)[0..7]
// where counter = unix_time / CODE_STEP_SEC. The Cloud Function recomputes
// it, so a phone that merely copies the beacon *name* cannot pass.
#define CODE_STEP_SEC        30
#define CODE_COMPANY_ID      0xFFFF   // Bluetooth SIG "internal/test" ID
#define CODE_VERSION         1
#define CODE_TAG_BYTES       8
#define TIME_VALID_AFTER     1700000000UL  // anything earlier = clock unset
#define WIFI_TIMEOUT_MS      30000UL
#define SYNC_RETRY_MS        60000UL       // retry after a failed sync
#define RESYNC_INTERVAL_MS   (6UL * 60UL * 60UL * 1000UL)  // every 6 hours

// ─── LED ───
#define LED_PIN 8

// ─── Global Objects ───
Adafruit_SSD1306 display(SCREEN_WIDTH, SCREEN_HEIGHT, &Wire, OLED_RESET);
bool oledReady = false;
#if ESP_ARDUINO_VERSION_MAJOR >= 4
// Retained on Core 4.x until verified without createServer() via arduino-cli.
BLEServer bleServer;
BLEAdvertising bleAdvertising;
#else
BLEAdvertising* pAdvertising = nullptr;
#endif

// Animation state
unsigned long startTime = 0;
unsigned long broadcastCount = 0;
int radarRadius = 0;
int radarFrame = 0;
unsigned long lastRadarUpdate = 0;
unsigned long lastDisplayUpdate = 0;

// Clock + code state
enum SyncState { SYNC_IDLE, SYNC_CONNECTING };
SyncState syncState = SYNC_IDLE;
unsigned long syncStartedAt = 0;
unsigned long lastSyncAttempt = 0;
unsigned long lastSyncOk = 0;
bool sntpStarted = false;
volatile bool timeSynced = false;      // set by the SNTP callback
bool clockValid = false;               // true once we have ever synced
uint32_t currentCounter = 0;           // last counter advertised (0 = none)
uint8_t beaconKey[16];

// ═══════════════════════════════════════════════════════════
//  BITMAP: FindMoSer Logo (16x16)
// ═══════════════════════════════════════════════════════════
static const unsigned char PROGMEM logo_bmp[] = {
  0b00000110, 0b01100000,
  0b00011111, 0b11111000,
  0b00111111, 0b11111100,
  0b01111111, 0b11111110,
  0b01111100, 0b00111110,
  0b11110000, 0b00001111,
  0b11100001, 0b10000111,
  0b11100011, 0b11000111,
  0b11100011, 0b11000111,
  0b11100001, 0b10000111,
  0b11110000, 0b00001111,
  0b01111100, 0b00111110,
  0b01111111, 0b11111110,
  0b00111111, 0b11111100,
  0b00011111, 0b11111000,
  0b00000110, 0b01100000,
};

// ═══════════════════════════════════════════════════════════
//  STARTUP ANIMATION
// ═══════════════════════════════════════════════════════════
void playStartupAnimation() {
  if (!oledReady) return;
  // Frame 1: Logo fade in (draw expanding circles)
  for (int r = 1; r <= 20; r += 2) {
    display.clearDisplay();
    display.drawCircle(64, 32, r, SSD1306_WHITE);
    display.display();
    delay(30);
  }

  // Frame 2: Show logo
  display.clearDisplay();
  display.drawBitmap(56, 8, logo_bmp, 16, 16, SSD1306_WHITE);
  display.setTextSize(1);
  display.setTextColor(SSD1306_WHITE);
  display.setCursor(28, 30);
  display.print("FindMoSer");
  display.setCursor(13, 42);
  display.setTextSize(1);
  display.print("Attendance Beacon");
  display.setCursor(8, 54);
  display.print("Cebu Eastern College");
  display.display();
  delay(2000);

  // Frame 3: Room name reveal
  display.clearDisplay();
  display.setTextSize(1);
  display.setCursor(30, 10);
  display.print("Assigned Room:");
  display.setTextSize(2);

  // Center the room label
  int16_t x, y;
  uint16_t w, h;
  display.getTextBounds(ROOM_LABEL, 0, 0, &x, &y, &w, &h);
  display.setCursor((128 - w) / 2, 28);
  display.print(ROOM_LABEL);

  display.setTextSize(1);
  display.setCursor(20, 52);
  display.print("Initializing BLE...");
  display.display();
  delay(1500);

  // Frame 4: BLE ready
  display.clearDisplay();
  display.setTextSize(1);
  display.setCursor(10, 25);
  display.print("BLE Broadcasting...");
  // Draw expanding signal waves
  for (int i = 0; i < 3; i++) {
    for (int r = 5; r <= 25; r += 5) {
      display.drawCircle(64, 50, r, SSD1306_WHITE);
      display.display();
      delay(50);
    }
    delay(100);
    display.fillRect(0, 40, 128, 24, SSD1306_BLACK);
    display.display();
  }

  delay(500);
}

// ═══════════════════════════════════════════════════════════
//  DRAW RADAR PULSE ANIMATION
// ═══════════════════════════════════════════════════════════
void drawRadarPulse(int centerX, int centerY) {
  // Draw 3 expanding arcs to simulate a radar/BLE signal pulse
  for (int i = 0; i < 3; i++) {
    int r = (radarFrame + i * 8) % 24;
    if (r > 0) {
      // Draw arc (top-right quadrant only for signal wave look)
      for (int angle = -60; angle <= 60; angle += 5) {
        float rad = angle * 3.14159 / 180.0;
        int px = centerX + (int)(r * sin(rad));
        int py = centerY - (int)(r * cos(rad));
        if (px >= 0 && px < 128 && py >= 0 && py < 64) {
          display.drawPixel(px, py, SSD1306_WHITE);
        }
      }
    }
  }
}

// ═══════════════════════════════════════════════════════════
//  DRAW MAIN DISPLAY
// ═══════════════════════════════════════════════════════════
void drawMainDisplay() {
  if (!oledReady) return;
  // Alternate 1 px shift every minute to reduce OLED burn-in on static pixels.
  int shift = (int)((millis() / 60000UL) & 1);
  display.clearDisplay();

  // ─── Top bar: "FindMoSer" + signal icon ───
  display.setTextSize(1);
  display.setTextColor(SSD1306_WHITE);
  display.setCursor(shift, shift);
  display.print("FindMoSer");

  // Signal strength bars (top right)
  for (int i = 0; i < 4; i++) {
    int barHeight = 3 + i * 2;
    int barX = 107 + shift + i * 5;
    display.fillRect(barX, 9 + shift - barHeight, 3, barHeight, SSD1306_WHITE);
  }

  // Separator line
  display.drawLine(0, 11 + shift, 127, 11 + shift, SSD1306_WHITE);

  // ─── Room name (large) ───
  display.setTextSize(2);
  int16_t x, y;
  uint16_t w, h;
  display.getTextBounds(ROOM_LABEL, 0, 0, &x, &y, &w, &h);
  display.setCursor(((128 - w) / 2) + shift, 16 + shift);
  display.print(ROOM_LABEL);

  // ─── BLE Radar animation (center area) ───
  drawRadarPulse(100 + shift, 38 + shift);

  // BLE icon dot (center of radar)
  display.fillCircle(100 + shift, 38 + shift, 2, SSD1306_WHITE);

  // ─── Bottom info bar ───
  display.drawLine(0, 50 + shift, 127, 50 + shift, SSD1306_WHITE);

  // Uptime
  unsigned long upSec = (millis() - startTime) / 1000;
  unsigned long hours = upSec / 3600;
  unsigned long mins = (upSec % 3600) / 60;
  unsigned long secs = upSec % 60;

  display.setTextSize(1);
  display.setCursor(shift, 53 + shift);
  display.print("UP ");
  if (hours > 0) {
    display.print(hours);
    display.print("h ");
  }
  if (hours > 0 || mins > 0) {
    display.print(mins);
    display.print("m ");
  }
  display.print(secs);
  display.print("s");

  // Code status (bottom right): CODE = rotating code live, SYNC = getting
  // time from Wi-Fi, NOCLK = no valid clock, so phones cannot check in.
  display.setCursor(85 + shift, 53 + shift);
  if (clockValid && currentCounter != 0) {
    display.printf("CODE %02lu", (unsigned long)(currentCounter % 100));
  } else if (syncState == SYNC_CONNECTING) {
    display.print("SYNC..");
  } else {
    display.print("NOCLK");
  }

  display.display();
}

// ═══════════════════════════════════════════════════════════
//  SETUP
// ═══════════════════════════════════════════════════════════
// ═══════════════════════════════════════════════════════════
//  ROTATING CODE
// ═══════════════════════════════════════════════════════════
bool parseKey() {
  const char* hex = BEACON_KEY_HEX;
  if (strlen(hex) != 32) return false;
  bool allZero = true;
  for (int i = 0; i < 16; i++) {
    char pair[3] = {hex[i * 2], hex[i * 2 + 1], 0};
    char* end = nullptr;
    beaconKey[i] = (uint8_t)strtoul(pair, &end, 16);
    if (end != pair + 2) return false;
    if (beaconKey[i] != 0) allZero = false;
  }
  return !allZero;
}

// tag = HMAC-SHA256(key, "FMS1" | roomId | counter big-endian)[0..7]
// Must match computeTag() in functions/src/beacon_code.js.
bool computeTagWith(const uint8_t* key, const char* room, uint32_t counter,
                    uint8_t* tagOut) {
  uint8_t msg[64];
  size_t len = 0;
  memcpy(msg, "FMS1", 4); len += 4;
  size_t roomLen = strlen(room);
  if (roomLen > 48) roomLen = 48;
  memcpy(msg + len, room, roomLen); len += roomLen;
  msg[len++] = (counter >> 24) & 0xFF;
  msg[len++] = (counter >> 16) & 0xFF;
  msg[len++] = (counter >> 8) & 0xFF;
  msg[len++] = counter & 0xFF;
  uint8_t digest[32] = {0};
  bool ok = false;
#if ESP_ARDUINO_VERSION_MAJOR >= 4
  if (psa_crypto_init() == PSA_SUCCESS) {
    psa_key_attributes_t attrs = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_usage_flags(&attrs, PSA_KEY_USAGE_SIGN_MESSAGE);
    psa_set_key_algorithm(&attrs, PSA_ALG_HMAC(PSA_ALG_SHA_256));
    psa_set_key_type(&attrs, PSA_KEY_TYPE_HMAC);
    psa_key_id_t keyId = 0;
    if (psa_import_key(&attrs, key, 16, &keyId) == PSA_SUCCESS) {
      size_t macLen = 0;
      if (psa_mac_compute(keyId, PSA_ALG_HMAC(PSA_ALG_SHA_256),
                          msg, len, digest, sizeof(digest), &macLen) == PSA_SUCCESS &&
          macLen == 32) {
        ok = true;
      }
      psa_destroy_key(keyId);
    }
    psa_reset_key_attributes(&attrs);
  }
#else
  if (mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256),
                      key, 16, msg, len, digest) == 0) {
    ok = true;
  }
#endif
  if (!ok) return false;
  memcpy(tagOut, digest, CODE_TAG_BYTES);
  return true;
}

bool computeTag(uint32_t counter, uint8_t* tagOut) {
  return computeTagWith(beaconKey, BEACON_ROOM_ID, counter, tagOut);
}

// Known-answer test shared with functions/test/beacon_code.test.js:
// key 00..0f, room "Room305", counter 58000000 -> 902d0dc994306ed2.
bool selfTestTag() {
  uint8_t key[16];
  for (int i = 0; i < 16; i++) key[i] = i;
  const uint8_t expected[CODE_TAG_BYTES] = {0x90, 0x2d, 0x0d, 0xc9, 0x94, 0x30, 0x6e, 0xd2};
  uint8_t tag[CODE_TAG_BYTES];
  if (!computeTagWith(key, "Room305", 58000000UL, tag)) return false;
  return memcmp(tag, expected, CODE_TAG_BYTES) == 0;
}

// Primary advertisement: flags + manufacturer data (the code), when the clock
// is valid. Scan response: the full name, which Android merges in.
// Manufacturer payload: company(2, LE) | version(1) | counter(4, BE) | tag(8)
void applyAdvertisement(uint32_t counter) {
  BLEAdvertisementData adv;
#if ESP_ARDUINO_VERSION_MAJOR >= 4
  adv.setFlags(BLEAdvFlag::GeneralDisc | BLEAdvFlag::BrEdrNotSupported);
  if (counter != 0) {
    uint8_t mfgPayload[1 + 4 + CODE_TAG_BYTES];
    mfgPayload[0] = CODE_VERSION;
    mfgPayload[1] = (counter >> 24) & 0xFF;
    mfgPayload[2] = (counter >> 16) & 0xFF;
    mfgPayload[3] = (counter >> 8) & 0xFF;
    mfgPayload[4] = counter & 0xFF;
    if (computeTag(counter, mfgPayload + 5)) {
      // Core 4.x prepends the 2-byte LE company ID and copies raw bytes directly.
      adv.setManufacturerData(CODE_COMPANY_ID, mfgPayload, sizeof(mfgPayload));
    } else {
      Serial.println("[CODE] ❌ HMAC computation failed; omitting code payload.");
    }
  }
  BLEAdvertisementData scanResponse;
  scanResponse.setName(BEACON_NAME);

  bleAdvertising.stop();
  bleAdvertising.setAdvertisementData(adv);
  bleAdvertising.setScanResponseData(scanResponse);
  bleAdvertising.start();
#else
  adv.setFlags(0x06); // LE General Discoverable, BR/EDR not supported
  if (counter != 0) {
    uint8_t payload[2 + 1 + 4 + CODE_TAG_BYTES];
    payload[0] = CODE_COMPANY_ID & 0xFF;
    payload[1] = (CODE_COMPANY_ID >> 8) & 0xFF;
    payload[2] = CODE_VERSION;
    payload[3] = (counter >> 24) & 0xFF;
    payload[4] = (counter >> 16) & 0xFF;
    payload[5] = (counter >> 8) & 0xFF;
    payload[6] = counter & 0xFF;
    if (computeTag(counter, payload + 7)) {
#if ESP_ARDUINO_VERSION_MAJOR >= 3
      String data;
      data.concat(reinterpret_cast<const char*>(payload), sizeof(payload));
#else
      std::string data(reinterpret_cast<char*>(payload), sizeof(payload));
#endif
      adv.setManufacturerData(data);
    } else {
      Serial.println("[CODE] ❌ HMAC computation failed; omitting code payload.");
    }
  }
  BLEAdvertisementData scanResponse;
  scanResponse.setName(BEACON_NAME);

  pAdvertising->stop();
  pAdvertising->setAdvertisementData(adv);
  pAdvertising->setScanResponseData(scanResponse);
  pAdvertising->start();
#endif
  broadcastCount++;
}

void refreshCode() {
  uint32_t counter = 0;
  if (clockValid) {
    time_t now = time(nullptr);
    if ((unsigned long)now > TIME_VALID_AFTER) counter = (uint32_t)(now / CODE_STEP_SEC);
  }
  if (counter == currentCounter) return;
  currentCounter = counter;
  applyAdvertisement(counter);
  Serial.printf("[CODE] counter=%lu %s\n", (unsigned long)counter,
                counter ? "(live)" : "(no clock, name only)");
}

// ═══════════════════════════════════════════════════════════
//  CLOCK SYNC (Wi-Fi + NTP, non-blocking)
// ═══════════════════════════════════════════════════════════
// Wi-Fi is only on while syncing. The ESP32 keeps time on its own between
// syncs, so the beacon keeps working if Wi-Fi drops later. It only stops
// advertising codes if it has never synced since power-on.
void onTimeSynced(struct timeval* tv) { timeSynced = true; }

void startSync() {
  Serial.printf("[TIME] Connecting to Wi-Fi '%s'...\n", WIFI_SSID);
  timeSynced = false;
  sntpStarted = false;
  WiFi.mode(WIFI_STA);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  syncState = SYNC_CONNECTING;
  syncStartedAt = millis();
  lastSyncAttempt = syncStartedAt;
}

void stopWifi() {
#if ESP_ARDUINO_VERSION_MAJOR >= 3
  if (esp_sntp_enabled()) esp_sntp_stop();
#else
  if (sntp_enabled()) sntp_stop();
#endif
  WiFi.disconnect(true);
  WiFi.mode(WIFI_OFF);
  syncState = SYNC_IDLE;
}

void updateSync() {
  unsigned long now = millis();
  if (syncState == SYNC_IDLE) {
    unsigned long wait = clockValid ? RESYNC_INTERVAL_MS : SYNC_RETRY_MS;
    if (lastSyncAttempt == 0 || now - lastSyncAttempt >= wait) startSync();
    return;
  }
  if (!sntpStarted && WiFi.status() == WL_CONNECTED) {
    Serial.println("[TIME] Wi-Fi connected, asking NTP...");
    esp_sntp_set_time_sync_notification_cb(onTimeSynced);
    configTime(0, 0, "time.google.com", "pool.ntp.org", "time.cloudflare.com");
    sntpStarted = true;
  }
  if (timeSynced && (unsigned long)time(nullptr) > TIME_VALID_AFTER) {
    clockValid = true;
    lastSyncOk = now;
    Serial.printf("[TIME] ✅ Synced: unix=%lu\n", (unsigned long)time(nullptr));
    stopWifi();
    return;
  }
  if (now - syncStartedAt >= WIFI_TIMEOUT_MS) {
    Serial.println(clockValid
        ? "[TIME] ⚠️ Resync failed; keeping the current clock."
        : "[TIME] ❌ Sync failed; no codes until the clock is set. Retrying in 60s.");
    stopWifi();
  }
}

void setup() {
  Serial.begin(115200);
  delay(500);

  // Setup LED
  pinMode(LED_PIN, OUTPUT);
  digitalWrite(LED_PIN, LOW);

  // Initialize I2C for OLED
  Wire.begin(SDA_PIN, SCL_PIN);

  // Initialize OLED
  oledReady = display.begin(SSD1306_SWITCHCAPVCC, SCREEN_ADDR);
  if (!oledReady) {
    Serial.println("[OLED] ❌ SSD1306 not found! Check wiring.");
    // Continue without display — BLE still works
  } else {
    Serial.println("[OLED] ✅ Display initialized");
    // Lower contrast to slow OLED burn-in on 24/7 classroom beacons.
    display.ssd1306_command(SSD1306_SETCONTRAST);
    display.ssd1306_command(0x4F);
    display.clearDisplay();
    display.display();
  }

  // Play startup animation
  playStartupAnimation();

  // Initialize BLE
  Serial.println("[BLE] Initializing...");
  Serial.print("[BLE] Beacon Name: ");
  Serial.println(BEACON_NAME);

  bool keyOk = parseKey();
  bool hmacOk = selfTestTag();
  Serial.println(hmacOk ? "[CODE] ✅ HMAC self-test passed"
                        : "[CODE] ❌ HMAC self-test FAILED");
  if (!keyOk || !hmacOk) {
    Serial.println(keyOk ? "[CODE] Halting: codes would not verify."
                         : "[CODE] ❌ BEACON_KEY_HEX must be 32 non-zero hex characters. Halting.");
    if (oledReady) {
      display.clearDisplay();
      display.setTextSize(1);
      display.setCursor(0, 20);
      display.print(keyOk ? "HMAC self-test fail" : "Bad BEACON_KEY_HEX");
      display.display();
    }
    while (true) delay(1000);
  }

#if ESP_ARDUINO_VERSION_MAJOR >= 4
  BTStatus bleStatus = BLE.begin(BEACON_NAME);
  if (!bleStatus) {
    Serial.printf("[BLE] ❌ BLE init failed (%s). Halting.\n", bleStatus.toString());
    while (true) delay(1000);
  }
  bleServer = BLE.createServer();
  BLE.setPower(9); // +9 dBm (matches ESP_PWR_LVL_P9)

  bleAdvertising = BLE.getAdvertising();
  bleAdvertising.setScanResponse(true);
  bleAdvertising.setInterval(ADV_INTERVAL_MS, ADV_INTERVAL_MS);
#else
  BLEDevice::init(BEACON_NAME);
  BLEDevice::setPower(ESP_PWR_LVL_P9);

  pAdvertising = BLEDevice::getAdvertising();
  // Scannable but non-connectable so a client connecting cannot halt room advertising.
  pAdvertising->setAdvertisementType(ADV_TYPE_SCAN_IND);
  pAdvertising->setScanResponse(true);

  uint16_t advInterval = (uint16_t)(ADV_INTERVAL_MS / 0.625);
  pAdvertising->setMinInterval(advInterval);
  pAdvertising->setMaxInterval(advInterval);
#endif

  // Name only until the clock is synced; refreshCode() adds the code later.
  applyAdvertisement(0);
  Serial.println("[BLE] ✅ Beacon is broadcasting (waiting for clock)!");
  startSync();

  startTime = millis();

  // Flash LED 3 times
  for (int i = 0; i < 3; i++) {
    digitalWrite(LED_PIN, HIGH);
    delay(150);
    digitalWrite(LED_PIN, LOW);
    delay(150);
  }
}

// ═══════════════════════════════════════════════════════════
//  LOOP
// ═══════════════════════════════════════════════════════════
void loop() {
  unsigned long now = millis();

  // Update radar animation every 160ms
  if (now - lastRadarUpdate >= 160) {
    radarFrame = (radarFrame + 1) % 24;
    lastRadarUpdate = now;
  }

  // Refresh OLED display every 500ms
  if (now - lastDisplayUpdate >= 500) {
    drawMainDisplay();
    lastDisplayUpdate = now;
  }

  // LED heartbeat blink (quick flash every 3 seconds)
  static unsigned long lastBlink = 0;
  static bool ledOn = false;
  if (!ledOn && (now - lastBlink >= 2900)) {
    digitalWrite(LED_PIN, HIGH);
    ledOn = true;
    lastBlink = now;
  } else if (ledOn && (now - lastBlink >= 100)) {
    digitalWrite(LED_PIN, LOW);
    ledOn = false;
    lastBlink = now;
  }

  // Keep the clock fresh and rotate the advertised code each time step.
  updateSync();
  refreshCode();

  static unsigned long lastLog = 0;
  if (now - lastLog >= 30000) {
    lastLog = now;
    Serial.printf("[%lus] '%s' counter=%lu clock=%s\n", now / 1000, BEACON_NAME,
                  (unsigned long)currentCounter, clockValid ? "ok" : "unset");
  }
}
