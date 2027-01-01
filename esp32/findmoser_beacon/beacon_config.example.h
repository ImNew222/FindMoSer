// ═══════════════════════════════════════════════════════════════
//  FindMoSer beacon — per-room configuration TEMPLATE
// ═══════════════════════════════════════════════════════════════
//  1. Copy this file to beacon_config.h in the same folder.
//     (beacon_config.h is git-ignored, so it never reaches GitHub.)
//  2. Run `npm run provision-beacon -- Room305` in FindMoSer/functions.
//     It stores the room's secret key in Firestore and prints the
//     BEACON_ROOM_ID and BEACON_KEY_HEX lines for you to paste here.
//  3. Fill in Wi-Fi details (campus Wi-Fi or a phone hotspot with internet).
//     2.4 GHz only: the ESP32-C3 cannot see 5 GHz networks.
//  4. Flash. Repeat from step 2 for every room. Each room needs its own key.
// ═══════════════════════════════════════════════════════════════
#pragma once

// Must equal the Firestore roomId used by schedules/sessions (e.g. "Room305").
// The advertised name becomes "FindMoSer_" BEACON_ROOM_ID.
#define BEACON_ROOM_ID  "Room305"

// Short label shown on the OLED.
#define ROOM_LABEL      "Room 305"

// 16-byte secret key as 32 hex characters, printed by provision-beacon.
// Keep it secret: anyone with this key can forge this room's codes.
#define BEACON_KEY_HEX  "00000000000000000000000000000000"

// Used only to set the clock (NTP), at boot and every 6 hours.
#define WIFI_SSID       "your-wifi-name"
#define WIFI_PASSWORD   "your-wifi-password"
