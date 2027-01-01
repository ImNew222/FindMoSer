# FindMoSer ESP32 BLE Beacons

**Cebu Eastern College — Rotating-Code Proximity Attendance Beacons**

This folder contains the Arduino sketch (`findmoser_beacon/findmoser_beacon.ino`) for the ESP32-C3 classroom beacons. Each beacon advertises `FindMoSer_<RoomId>` together with a rotating 30-second HMAC-SHA256 proximity code that the `submitAttendance` Cloud Function verifies.

---

## Hardware & Wiring (0.96" I2C OLED)

| OLED Pin | ESP32-C3 Pin |
|----------|--------------|
| VCC      | 3.3V         |
| GND      | GND          |
| SDA      | GPIO 4       |
| SCL      | GPIO 5       |

Default I2C address is `0x3C` (try `0x3D` if the display stays blank).

---

## Setup Checklist

### Step 1: Install Arduino IDE, Board Support & Libraries

1. Install **Arduino IDE** from https://www.arduino.cc/en/software.
2. Go to **File → Preferences** and add this URL to **Additional Board Manager URLs**:
   ```text
   https://espressif.github.io/arduino-esp32/package_esp32_index.json
   ```
3. Go to **Tools → Board → Boards Manager**, search **"ESP32"**, and install **esp32 by Espressif Systems**.
4. Select **Tools → Board → esp32 → ESP32C3 Dev Module**.
5. Select **Tools → Partition Scheme → Huge APP (3MB No OTA/1MB SPIFFS)** (`PartitionScheme=huge_app`). On ESP32 Arduino core `4.0.0`, the default 1.3 MB partition overflows by ~62 KB (`1373377 / 1310720` bytes).
6. Open **Tools → Manage Libraries...** and install:
   - **Adafruit SSD1306** (by Adafruit)
   - **Adafruit GFX Library** (by Adafruit)

### Step 2: Provision a Per-Room Secret Key

Run this once per classroom from `FindMoSer/functions/` (each room must have its own key; add `--rotate` only when intentionally replacing an existing key, which requires reflashing that beacon):

```sh
cd FindMoSer/functions
GOOGLE_APPLICATION_CREDENTIALS=../../serviceAccountKey.json npm run provision-beacon -- Room305
```

This writes `beacon_keys/<RoomId>` in Firestore (accessible only to the Admin SDK / Cloud Function) and prints the `BEACON_ROOM_ID` and `BEACON_KEY_HEX` lines to paste into `beacon_config.h`.

### Step 3: Create `beacon_config.h` (Git-Ignored)

Copy `findmoser_beacon/beacon_config.example.h` to `findmoser_beacon/beacon_config.h` and fill in:

| Macro | Value |
|-------|-------|
| `BEACON_ROOM_ID` | Exact match to the Firestore schedule's Room ID (`[A-Za-z0-9_-]`, max 19 chars, e.g. `"Room305"`). Advertised name becomes `FindMoSer_<BEACON_ROOM_ID>`. |
| `ROOM_LABEL` | Short label shown on the OLED (e.g. `"Room 305"`). |
| `BEACON_KEY_HEX` | 32-character hex secret printed by `provision-beacon`. Never leave the all-zero placeholder — the sketch refuses to start with it. |
| `WIFI_SSID` / `WIFI_PASSWORD` | **2.4 GHz Wi-Fi only** (campus Wi-Fi or phone hotspot with internet). ESP32-C3 cannot connect to 5 GHz networks. |

> **Never commit `beacon_config.h`** (it is git-ignored because it contains the room's secret key and Wi-Fi credentials). Do not edit `findmoser_beacon.ino` per room.

### Step 4: Flash & Verify

1. Connect the ESP32-C3 over USB and open `findmoser_beacon/findmoser_beacon.ino` in Arduino IDE.
2. Select the serial port under **Tools → Port** and click **Upload**.
3. Open **Serial Monitor** at **115200 baud** and confirm:
   - `"HMAC self-test passed"` — shared protocol vector verified on boot
   - `"Synced"` — NTP clock sync succeeded over Wi-Fi
   - `"counter=... (live)"` — rotating 30-second proximity codes are now being advertised
4. Check the OLED bottom-right status:
   - `CODE <nn>` — clock synced and rotating code is live (students can check in)
   - `SYNC..` — connecting to Wi-Fi / NTP for clock sync
   - `NOCLK` — no valid clock yet; beacon broadcasts its name only and retries Wi-Fi every 60 s (check-ins cannot verify until synced)
5. The onboard LED (GPIO 8) flashes once every 3 seconds as a heartbeat.

Repeat Steps 2–4 for each classroom beacon.

---

## Wi-Fi & Power Behavior

- Wi-Fi is only used to sync the clock from NTP at **boot** and **every 6 hours**, and is turned off between syncs.
- Once synced, the ESP32 keeps time locally and **continues advertising rotating codes even if Wi-Fi drops**.
- A standard 5V/1A USB power source powers each beacon continuously.

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| Sketch too big / overflows partition | On ESP32 Arduino core `4.0.0`, set **Tools → Partition Scheme → Huge APP (3MB No OTA/1MB SPIFFS)** (`PartitionScheme=huge_app`). |
| Upload fails | Hold the **BOOT** button on the ESP32-C3 while uploading. |
| No serial output | Set Serial Monitor to **115200 baud**. |
| OLED blank / not found | Check SDA (GPIO 4), SCL (GPIO 5), 3.3V/GND wiring, or try address `0x3D`. |
| Halts with `Bad BEACON_KEY_HEX` | Replace the placeholder in `beacon_config.h` with the 32-hex key from `provision-beacon`. |
| Stuck on `NOCLK` | Confirm the network is **2.4 GHz** with internet access (campus captive portals block NTP; test with a phone hotspot). |
| App cannot check in | Verify `BEACON_ROOM_ID` matches the schedule's Room ID exactly, the beacon shows `CODE`, and `beacon_keys/<RoomId>` exists in Firestore. |
