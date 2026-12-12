/*
  Tablet dispenser v2 firmware, phone-app version (replaces the Blynk version).
  Board: v2 Wi-Fi board (ESP32-C3-WROOM-02-N4). Arduino: board "ESP32C3 Dev Module" (esp32 core 3.x),
  USB CDC On Boot: Enabled, Partition Scheme: "Huge APP (3MB No OTA/1MB SPIFFS)".
  Libraries: RTClib (Adafruit), ArduinoJson (Benoit Blanchon, v7).
  Nothing to fill in: Wi-Fi and the app account are sent from the phone app over Bluetooth.

  Front button (only power and Bluetooth), bryan 2026-12-11 (the usual gadget layout):
    - short press         = turn ON (2 blinks). Already on: 2 quick blinks, nothing else. A new unit ships OFF.
    - hold 5 s, let go    = Bluetooth on for 10 minutes (light goes solid at 5 s; then a blink every second,
                            solid while the phone is connected). The ONLY way Bluetooth turns on (except bench mode
                            on USB). While on Bluetooth it also syncs with the app every 30 s in Wi-Fi mode.
                            Short press ends it early.
    - hold 10 s, let go   = factory reset (light flickers at 10 s; 10 fast blinks): wipes Wi-Fi, account, name,
                            mode, dose count and schedule, stays on.
    - no off button: batteries out is the only "off" (OFF_BY_HOLD = true brings back hold 3 s = off).
    - batteries in        = back to how it was (on, or off for a brand-new unit).
  Everything else (drop now, refilled, dose interval, name) is done in the app.

  Dosing (as before): one tablet every DOSE interval (default 30 days) counted from the last drop.
  The due time is kept in flash and the DS3231 keeps time, so a battery change doesn't reset it.

  Two modes, picked in the app when you add the dispenser:
  - Bluetooth only: no Wi-Fi, no account. Hold the button 5 s, then the app connects directly to read the
    status and to drop, test-drop, refill or change the interval. The phone sets the clock each time it connects.
    The dispenser only wakes for doses. Bluetooth only ever turns on after a button press (setup or changes).
    If the batteries come out the clock stops (no coin cell): it carries on from the last time it saved, so the
    schedule only slips by the minutes the batteries were out; the phone corrects it the next time it connects.
  - Wi-Fi + app (below).

  Cloud: Firebase Realtime Database (your own free Firebase project), REST over HTTPS.
    /users/<uid>/devices/<id>/state   written by the dispenser on every check-in
    /users/<uid>/devices/<id>/cmd     written by the app: drop, refill, interval_days, checkin_hours, name
  The dispenser checks in every CHECKIN hours (default 6, set in the app), when a dose drops,
  and every 30 s while in pairing mode.

  LED: 2 blinks = powered on, 1 long = powered off, 1 short flash = "I'm off" (button pressed while off),
       1 blink a second = pairing, 3 fast = Wi-Fi + account OK, 6 fast = setup failed, 5 fast at start = clock missing.

  UNTESTED on hardware. Bench test by setting the dose interval to 1 day in the app, or DOSE_TEST_MINUTES below.
*/
#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <Preferences.h>
#include <RTClib.h>
#include <ArduinoJson.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLE2902.h>
#include <esp_sleep.h>
#include <esp_mac.h>
#include <driver/gpio.h>
#include <time.h>
#include <esp_system.h>
#include <esp_bt.h>
#include "soc/rtc_cntl_reg.h"

#define FW_VERSION "app-1.9.0"

// ---------------- settings ----------------
#ifndef DOSE_TEST_MINUTES
#define DOSE_TEST_MINUTES 0                  // >0 overrides the interval (bench testing only; CI builds a 10-minute test .bin)
#endif
// Carousel size. bryan's printed carousel is the 7-slot tangential one (8 positions: 7 slots + the solid home spot).
// For the 9-slot carousel build with -DCAROUSEL_SLOTS=9 (GitHub builds both .bin files).
#ifndef CAROUSEL_SLOTS
#define CAROUSEL_SLOTS 7
#endif
const uint8_t  SLOTS = CAROUSEL_SLOTS;      // tablets the carousel holds
const uint8_t  CAR_POS = CAROUSEL_SLOTS + 1; // carousel positions (one turn = CAR_POS steps of one slot)
const float    STEPS_PER_REV = 2048.0;
const uint16_t STEP_MS = 8;
const float    LOW_BATT_V = 5.0;
const float    DIVIDER = (1000.0 + 330.0) / 330.0;
const uint32_t WIFI_TIMEOUT_MS = 15000;
const uint32_t PAIR_MS = 10UL * 60UL * 1000UL;   // Bluetooth window after a short press; stays open while the phone is connected
const uint32_t PAIR_SYNC_MS = 30000;
const uint32_t HOLD_MS = 3000;              // only used if OFF_BY_HOLD (hold and let go = power off)
const uint32_t BT_HOLD_MS = 5000;           // hold this long, let go = Bluetooth on (setup / changes)
const uint32_t RESET_HOLD_MS = 10000;       // hold this long, let go = factory reset
const bool     OFF_BY_HOLD = false;         // bryan 2026-12-11: no off button (batteries out is the only "off")

// ---------------- pins (pcb_wifi/board.py) ----------------
const uint8_t PIN_SDA = 0, PIN_SCL = 8;
const uint8_t PIN_BUTTON = 2;               // plug J3 (BUTTON) to GND, 100k pull-up; wakes from deep sleep
const uint8_t PIN_HOME = 1;                 // plug J6 (HOME), normally-open reed switch, 100k pull-up: LOW at home (magnet over it)
const uint8_t PIN_BATT = 3;                 // 1M / 330k divider
const uint8_t PIN_AIN1 = 4, PIN_BIN1 = 5, PIN_AIN2 = 6, PIN_BIN2 = 7;   // ULN2003 IN1..IN4
const uint8_t PIN_LED = 10;
const uint8_t PIN_RTC_PWR = 20;
// Board rev 2 (2026-12-12): USB_SENSE on GPIO21 (100k/100k from VBUS: HIGH when USB power is in, any charger).
// Rev 1 boards have nothing there, so it's only read when BOARD_REV >= 2 (CI builds both).
#ifndef BOARD_REV
#define BOARD_REV 1
#endif
const uint8_t PIN_USB_SENSE = 21;
bool usbPowered() {
#if BOARD_REV >= 2
  pinMode(PIN_USB_SENSE, INPUT);
  return digitalRead(PIN_USB_SENSE) == HIGH;
#else
  return false;
#endif
}

// ---------------- BLE (must match the app: lib/ble.dart) ----------------
#define BLE_SERVICE "6e1a0001-7d3c-4f5b-9a20-d15c0ffee001"
#define BLE_CONFIG  "6e1a0002-7d3c-4f5b-9a20-d15c0ffee001"   // write: "key=value", "key+=more", "save", "drop", "refill=N", "exit"
#define BLE_INFO    "6e1a0003-7d3c-4f5b-9a20-d15c0ffee001"   // read/notify: JSON status

// ---------------- state (flash) ----------------
Preferences prefs;
uint8_t  dosesGiven = 0, fault = 0, powered = 1;
uint32_t nextDue = 0, lastDrop = 0;
uint16_t intervalDays = 30;
uint8_t  checkinHours = 6;
uint8_t  bleOnly = 0;                       // 1 = Bluetooth-only mode: no Wi-Fi, no account, phone sets the clock
String   cfgSsid, cfgPass, cfgKey, cfgDb, cfgTok, cfgUid, cfgName;
String   devId;
const uint32_t TIME_MIN = 1767225600UL;     // 2026-01-01

RTC_DS3231 rtc;
bool rtcOk = false;
bool clockEstimated = false;                // clock restored from flash after a battery swap (not yet corrected)
int8_t phase = 0;
long posSteps = 0;

// Test mode (set from the app, Settings > Test mode): one drop every N minutes instead of every N days. 0 = off.
uint16_t testMinutes = 0;
// Months with no drops (set from the app): bit 0 = January ... bit 11 = December. 0 = drop every month.
uint16_t skipMonths = 0;
void loadState() {
  prefs.begin("disp", false);
  dosesGiven = prefs.getUChar("doses", 0);
  fault = prefs.getUChar("fault", 0);
  nextDue = prefs.getULong("due", 0);
  lastDrop = prefs.getULong("last", 0);
  powered = prefs.getUChar("pwr", 0);         // a brand-new unit starts OFF: a short press turns it on
  intervalDays = prefs.getUShort("ivl", 30);
  checkinHours = prefs.getUChar("chk", 6);
  testMinutes = prefs.getUShort("tmin", DOSE_TEST_MINUTES);
  skipMonths = prefs.getUShort("skipm", 0) & 0x0FFF;
  cfgSsid = prefs.getString("ssid", ""); cfgPass = prefs.getString("pass", "");
  cfgKey = prefs.getString("key", "");   cfgDb = prefs.getString("db", "");
  cfgTok = prefs.getString("tok", "");   cfgUid = prefs.getString("uid", "");
  cfgName = prefs.getString("name", "Dispenser");
  bleOnly = prefs.getUChar("ble", 0);
}
void saveState() {
  prefs.putUChar("doses", dosesGiven); prefs.putUChar("fault", fault);
  prefs.putULong("due", nextDue); prefs.putULong("last", lastDrop); prefs.putUChar("pwr", powered);
  prefs.putUShort("ivl", intervalDays); prefs.putUChar("chk", checkinHours);
}
// Breadcrumbs: a short log kept in flash of what happened while on batteries (no USB to print to).
// Bench mode (USB from a PC) prints it, then clears it.
void crumb(const String &c) {
  String d = prefs.getString("dbg", "");
  d += c; d += ' ';
  if (d.length() > 400) d = d.substring(d.length() - 400);
  prefs.putString("dbg", d);
}
void saveConfig() {
  prefs.putString("ssid", cfgSsid); prefs.putString("pass", cfgPass);
  prefs.putString("key", cfgKey);   prefs.putString("db", cfgDb);
  prefs.putString("tok", cfgTok);   prefs.putString("uid", cfgUid);
  prefs.putString("name", cfgName);
  prefs.putUChar("ble", bleOnly);
}
bool cloudReady() { return !bleOnly && cfgSsid.length() && cfgKey.length() && cfgDb.length() && cfgTok.length() && cfgUid.length(); }
bool configured() { return bleOnly || cloudReady(); }   // set up in either mode

void blink(uint8_t n, uint16_t on = 60, uint16_t off = 200) {
  for (uint8_t i = 0; i < n; i++) { digitalWrite(PIN_LED, HIGH); delay(on); digitalWrite(PIN_LED, LOW); delay(off); }
}

float batteryVolts() {
  analogSetPinAttenuation(PIN_BATT, ADC_11db);
  uint32_t mv = 0;
  for (int i = 0; i < 8; i++) mv += analogReadMilliVolts(PIN_BATT);
  return mv / 8.0 / 1000.0 * DIVIDER;
}

// ---- clock: runs on its backup pin (3.3 V rail) while we sleep; VCC only while awake ----
void rtcOn()  { pinMode(PIN_RTC_PWR, OUTPUT); digitalWrite(PIN_RTC_PWR, HIGH); delay(5); Wire.begin(PIN_SDA, PIN_SCL); }
void rtcOff() { Wire.end(); digitalWrite(PIN_RTC_PWR, LOW); }
uint32_t nowUnix() { return rtcOk ? rtc.now().unixtime() : 0; }

uint32_t intervalSecs() { return testMinutes > 0 ? 60UL * testMinutes : 86400UL * intervalDays; }

// A drop that falls in a skipped month moves to the 1st of the next allowed month, 15:00 UTC (9-10 AM Central).
uint32_t skipAdjust(uint32_t t) {
  if (!skipMonths || skipMonths == 0x0FFF || t < TIME_MIN) return t;
  for (int i = 0; i < 12; i++) {
    DateTime d(t);
    if (!(skipMonths & (1 << (d.month() - 1)))) return t;
    int y = d.year(), m = d.month() + 1; if (m > 12) { m = 1; y++; }
    t = DateTime(y, m, 1, 15, 0, 0).unixtime();
  }
  return t;
}

void scheduleNext(bool afterDrop) {
  uint32_t n = nowUnix();
  if (n < TIME_MIN) return;                 // no valid time yet: wait for the internet clock
  uint32_t interval = intervalSecs();
  bool valid = nextDue >= TIME_MIN && nextDue <= skipAdjust(n + interval) + 86400UL;
  if (afterDrop || !valid) nextDue = n + interval;
  else if (nextDue <= n + 60) nextDue = n + 120;   // came due while off or the batteries were out
  nextDue = skipAdjust(nextDue);
  saveState();
}

// interval changed in the app: count from the last drop (or from now if there wasn't one)
void rescheduleForInterval() {
  uint32_t n = nowUnix();
  if (n < TIME_MIN) return;
  uint32_t base = lastDrop >= TIME_MIN ? lastDrop : n;
  nextDue = base + intervalSecs();
  if (nextDue <= n + 60) nextDue = n + 120;
  nextDue = skipAdjust(nextDue);
  saveState();
}

// ---------------- motor: upright carousel (2026-12-05) ----------------
// Home = the solid spot over the drop slot. 2026-12-06: a magnet in the carousel bottom closes a reed switch under the
// floor; the closed window is roughly 15-30 deg wide, centred on home.
// Dose k: from home turn forward k slots (slot k over the drop slot), wait, then come back the same way
// (only already-empty slots pass over the drop slot) and re-home. Homing always searches BACKWARD so a full
// slot never passes the drop slot: find the window's first edge, carry on to its other edge, park in the middle.
const long SLOT_STEPS_X10 = lround(STEPS_PER_REV * 10.0 / CAR_POS);   // slot pitch x10 (avoids rounding drift)
long slotPos(int k) { return (SLOT_STEPS_X10 * k + 5) / 10; }
const long DEG30 = lround(STEPS_PER_REV * 40.0 / 360.0);   // (name kept) 40 deg: just outside the home groove
const long WIN_MAX = lround(STEPS_PER_REV * 75.0 / 360.0);   // the reed window is well under this

const int HOME_TRIM = 0;   // steps after centring on the magnet: + = forward, - = backward (~13 steps per mm at the chute); set from the bench test
bool atHome() { return digitalRead(PIN_HOME) == LOW; }   // reed closed = magnet over it = home

void coils(int8_t p) {
  static const uint8_t a1[4] = {1, 0, 0, 1}, a2[4] = {0, 1, 1, 0};
  static const uint8_t b1[4] = {1, 1, 0, 0}, b2[4] = {0, 0, 1, 1};
  digitalWrite(PIN_AIN1, a1[p]); digitalWrite(PIN_AIN2, a2[p]);
  digitalWrite(PIN_BIN1, b1[p]); digitalWrite(PIN_BIN2, b2[p]);
}
void motorOn()  { coils(phase); delay(20); }
void motorOff() { digitalWrite(PIN_AIN1, LOW); digitalWrite(PIN_AIN2, LOW); digitalWrite(PIN_BIN1, LOW); digitalWrite(PIN_BIN2, LOW); }
void stepOnce(int8_t dir) { phase = (phase + (dir > 0 ? 1 : 3)) & 3; coils(phase); posSteps += dir; delay(STEP_MS); }
void moveTo(long target) { while (posSteps != target) stepOnce(target > posSteps ? 1 : -1); }

// search backward up to maxSteps for the home window, then centre in it; posSteps = 0 there
bool homeBackward(long maxSteps) {
  long i = 0;
  // already inside the window (normal when parked): step forward out of it first, so the backward pass below measures
  // the WHOLE window and centres properly (half a window forward, ~9 deg, keeps slot 1 off the drop slot)
  for (long f = 0; atHome(); f++) { if (f > WIN_MAX) return false; stepOnce(1); }
  if (!atHome()) {
    while (!atHome()) { if (++i > maxSteps) return false; stepOnce(-1); }
  }
  // inside the window (or just entered it): walk to its far (backward) edge, counting
  long w = 0;
  while (atHome()) { if (++w > WIN_MAX) return false; stepOnce(-1); }
  // now just past the backward edge; the window was w steps wide from where we entered
  for (long k = 0; k < (w + 1) / 2; k++) stepOnce(1);
  for (int k = 0; k < abs(HOME_TRIM); k++) stepOnce(HOME_TRIM > 0 ? 1 : -1);   // fine-tune home over the chute
  posSteps = 0;
  return true;   // (with a trim it may sit just past the window edge)
}

bool dispense() {
  if (dosesGiven >= SLOTS) return false;
  int k = dosesGiven + 1;                       // the slot to empty now (1..SLOTS)
  motorOn();
  // normally parked at home; if not (power cut mid-turn), come back: it can only be past home in the forward direction
  if (!homeBackward(STEPS_PER_REV)) { motorOff(); fault = 3; saveState(); return false; }
  moveTo(slotPos(k));                           // slot k over the drop slot
  delay(800);
  moveTo(DEG30);                                // back over the empty slots to just short of home
  bool homed = homeBackward(DEG30 + WIN_MAX);
  motorOff();
  dosesGiven++;
  fault = homed ? 0 : 3;
  lastDrop = nowUnix();
  saveState();
  return homed;
}

void refilled(uint8_t loaded) {
  if (loaded > SLOTS) loaded = SLOTS;
  motorOn(); bool ok = homeBackward(STEPS_PER_REV); motorOff();
  dosesGiven = SLOTS - loaded; fault = ok ? 0 : 3;
  scheduleNext(false);
}

bool doseDue() { return powered && rtcOk && nextDue >= TIME_MIN && nowUnix() + 60 >= nextDue && dosesGiven < SLOTS; }
bool doseIfDue() { if (!doseDue()) return false; dispense(); scheduleNext(true); return true; }

// The board's 3.3 V rail dips when the radio transmits (bryan's log 2026-12-11: "Brownout detector was
// triggered" right after advertising started, on USB and on batteries). While the radio (Bluetooth or Wi-Fi) is on
// we turn the brownout reset off and use low transmit power; it's turned back on when the radio stops.
uint32_t bodSaved = 0; bool bodOff = false, bleActive = false;
// 1.6.2 only cleared the detector register, but on the C3 the "E BOD" restart comes from the brownout
// INTERRUPT (its handler calls esp_restart), so that has to be masked too (bryan's log, 1.6.2).
#ifndef RTC_CNTL_BROWN_OUT_INT_ENA
#define RTC_CNTL_BROWN_OUT_INT_ENA (BIT(9))
#endif
#ifndef RTC_CNTL_BROWN_OUT_INT_CLR
#define RTC_CNTL_BROWN_OUT_INT_CLR (BIT(9))
#endif
uint32_t bodIntSaved = 0;
void brownoutOff() {
  if (bodOff) return;
  bodIntSaved = READ_PERI_REG(RTC_CNTL_INT_ENA_REG) & RTC_CNTL_BROWN_OUT_INT_ENA;
  CLEAR_PERI_REG_MASK(RTC_CNTL_INT_ENA_REG, RTC_CNTL_BROWN_OUT_INT_ENA);
  WRITE_PERI_REG(RTC_CNTL_INT_CLR_REG, RTC_CNTL_BROWN_OUT_INT_CLR);
  bodSaved = READ_PERI_REG(RTC_CNTL_BROWN_OUT_REG); WRITE_PERI_REG(RTC_CNTL_BROWN_OUT_REG, 0);
  bodOff = true;
}
void brownoutOn() {
  if (!bodOff) return;
  WRITE_PERI_REG(RTC_CNTL_BROWN_OUT_REG, bodSaved);
  delay(5);
  WRITE_PERI_REG(RTC_CNTL_INT_CLR_REG, RTC_CNTL_BROWN_OUT_INT_CLR);   // drop anything latched while it was off
  if (bodIntSaved) SET_PERI_REG_MASK(RTC_CNTL_INT_ENA_REG, RTC_CNTL_BROWN_OUT_INT_ENA);
  bodOff = false;
}

// ---------------- Wi-Fi ----------------
bool wifiUp() {
  if (WiFi.status() == WL_CONNECTED) return true;
  if (!cfgSsid.length()) return false;
  brownoutOff();
  WiFi.mode(WIFI_STA);
  WiFi.setTxPower(WIFI_POWER_8_5dBm);       // lower peak current (the 3.3 V rail dips at full power)
  WiFi.begin(cfgSsid.c_str(), cfgPass.c_str());
  uint32_t t0 = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - t0 < WIFI_TIMEOUT_MS) delay(100);
  return WiFi.status() == WL_CONNECTED;
}
void wifiDown() { WiFi.disconnect(true); WiFi.mode(WIFI_OFF); if (!bleActive) { delay(50); brownoutOn(); } }

void syncTime() {                           // NTP -> DS3231 if it's off by more than 2 s
  configTime(0, 0, "pool.ntp.org", "time.google.com");
  struct tm t; if (!getLocalTime(&t, 5000)) return;
  time_t n = time(nullptr);
  if (rtcOk && n > (time_t)TIME_MIN && labs((long)(n - (time_t)nowUnix())) > 2) rtc.adjust(DateTime((uint32_t)n));
  if (n > (time_t)TIME_MIN) clockEstimated = false;
  if (nextDue < TIME_MIN) scheduleNext(false);   // first time we know the date
}

// ---------------- Firebase (REST) ----------------
String idToken;
uint32_t idTokenAt = 0;

int httpCall(const char *method, const String &url, const String &body, String *out, const char *ctype = "application/json") {
  WiFiClientSecure c; c.setInsecure();      // no certificate check (keeps it simple on a home network)
  HTTPClient h; h.setTimeout(10000);
  if (!h.begin(c, url)) return -1;
  if (body.length()) h.addHeader("Content-Type", ctype);
  int code = h.sendRequest(method, body);
  if (out) *out = code > 0 ? h.getString() : "";
  h.end();
  return code;
}

// swaps the long-lived refresh token (sent by the app) for a 1-hour ID token
bool getToken() {
  if (idToken.length() && millis() - idTokenAt < 50UL * 60UL * 1000UL) return true;
  String out;
  int code = httpCall("POST", "https://securetoken.googleapis.com/v1/token?key=" + cfgKey,
                      "grant_type=refresh_token&refresh_token=" + cfgTok, &out, "application/x-www-form-urlencoded");
  if (code != 200) return false;
  JsonDocument d;
  if (deserializeJson(d, out)) return false;
  idToken = d["id_token"].as<String>();
  String rt = d["refresh_token"].as<String>();
  if (rt.length() > 20 && rt != cfgTok) { cfgTok = rt; prefs.putString("tok", cfgTok); }
  idTokenAt = millis();
  return idToken.length() > 20;
}

String devUrl(const String &sub) {
  String db = cfgDb; while (db.endsWith("/")) db.remove(db.length() - 1);
  return db + "/users/" + cfgUid + "/devices/" + devId + sub + ".json?auth=" + idToken;
}

String statusText() {
  if (!powered) return "Off";
  if (fault) return "Jam";
  if (dosesGiven >= SLOTS) return "Empty";
  if (!usbPowered() && batteryVolts() < LOW_BATT_V) return "Low battery";   // on USB (rev 2) VBAT reads ~4.6 V: not a low battery
  return "OK";
}

bool reportState() {
  JsonDocument d;
  d["name"] = cfgName;
  d["left"] = SLOTS - dosesGiven;
  d["slots"] = SLOTS;
  d["battery_v"] = round(batteryVolts() * 100) / 100.0;
  d["status"] = statusText();
  d["fault"] = fault;
  d["on"] = powered ? true : false;
  d["next_due"] = nextDue;
  d["last_drop"] = lastDrop;
  d["device_time"] = nowUnix();
  d["interval_days"] = intervalDays; d["test_minutes"] = testMinutes; d["skip_months"] = skipMonths;
  d["usb"] = usbPowered();
  d["checkin_hours"] = checkinHours;
  d["fw"] = FW_VERSION;
  d["rssi"] = WiFi.RSSI();
  d["last_seen"][".sv"] = "timestamp";      // server time in ms
  String body; serializeJson(d, body);
  return httpCall("PUT", devUrl("/state"), body, nullptr) == 200;
}

void delCmd(const char *k) { httpCall("DELETE", devUrl(String("/cmd/") + k), "", nullptr); }

// returns true if something was done
bool handleCommands() {
  String out;
  if (httpCall("GET", devUrl("/cmd"), "", &out) != 200) return false;
  if (out == "null" || !out.length()) return false;
  JsonDocument d;
  if (deserializeJson(d, out)) return false;
  bool did = false;
  if (!d["name"].isNull()) { cfgName = d["name"].as<String>().substring(0, 40); prefs.putString("name", cfgName); delCmd("name"); did = true; }
  if (!d["interval_days"].isNull()) {
    int v = d["interval_days"].as<int>(); if (v >= 1 && v <= 120) { intervalDays = v; rescheduleForInterval(); }
    delCmd("interval_days"); did = true;
  }
  if (!d["checkin_hours"].isNull()) {
    int v = d["checkin_hours"].as<int>(); if (v >= 1 && v <= 24) { checkinHours = v; saveState(); }
    delCmd("checkin_hours"); did = true;
  }
  if (!d["refill"].isNull()) { int n = d["refill"].as<int>(); delCmd("refill"); refilled(n < 0 ? 0 : n); did = true; }
  if (!d["drop"].isNull()) {            // delete first so a reset mid-drop can't repeat it
    delCmd("drop");
    if (powered && dispense()) scheduleNext(true);
    did = true;
  }
  return did;
}

// one sync with the app. Leaves Wi-Fi up if keepWifi.
bool cloudSync(bool keepWifi) {
  if (!cloudReady()) return false;
  bool ok = false;
  if (wifiUp()) {
    syncTime();
    if (getToken()) {
      if (powered) handleCommands();
      ok = reportState();
    }
  }
  if (!keepWifi) wifiDown();
  return ok;
}

// ---------------- BLE pairing ----------------
QueueHandle_t bleQ;
struct BleMsg { char s[256]; };
BLECharacteristic *infoChar = nullptr;
volatile bool bleConnected = false;
String lastResult = "";

class CfgCb : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    String v = c->getValue();
    BleMsg m; size_t n = v.length() < sizeof m.s - 1 ? v.length() : sizeof m.s - 1;
    memcpy(m.s, v.c_str(), n); m.s[n] = 0;
    xQueueSend(bleQ, &m, 0);
  }
};
class SrvCb : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { bleConnected = true; Serial.println("[ble] phone connected"); }
  void onDisconnect(BLEServer *s) override { bleConnected = false; Serial.println("[ble] phone disconnected"); s->startAdvertising(); }
};

String infoJson() {
  JsonDocument d;
  d["id"] = devId; d["name"] = cfgName; d["fw"] = FW_VERSION;
  d["left"] = SLOTS - dosesGiven; d["slots"] = SLOTS; d["fault"] = fault;
  d["battery_v"] = round(batteryVolts() * 100) / 100.0;
  d["wifi"] = cfgSsid; d["paired"] = configured(); d["result"] = lastResult;
  d["mode"] = bleOnly ? "ble" : "cloud";
  d["clock"] = nowUnix() < TIME_MIN ? "unset" : clockEstimated ? "estimated" : "ok";
  d["on"] = powered ? true : false; d["status"] = statusText();
  d["next_due"] = nextDue; d["last_drop"] = lastDrop; d["device_time"] = nowUnix();
  d["interval_days"] = intervalDays; d["checkin_hours"] = checkinHours; d["test_minutes"] = testMinutes; d["skip_months"] = skipMonths; d["usb"] = usbPowered();
  String s; serializeJson(d, s); return s;
}
void pushInfo() { if (!infoChar) return; infoChar->setValue(infoJson().c_str()); if (bleConnected) infoChar->notify(); }

void bleStart() {
  brownoutOff(); bleActive = true;
  bleQ = xQueueCreate(24, sizeof(BleMsg));
  String name = "Dispenser-" + devId.substring(devId.length() - 4);
  BLEDevice::init(name.c_str());
  BLEDevice::setMTU(517);
  // low transmit power (0 dBm, was the default +9): far less current per packet, still fine across a room
  esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_DEFAULT, ESP_PWR_LVL_N0);
  esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_ADV, ESP_PWR_LVL_N0);
  esp_ble_tx_power_set(ESP_BLE_PWR_TYPE_CONN_HDL0, ESP_PWR_LVL_N0);
  BLEServer *srv = BLEDevice::createServer();
  srv->setCallbacks(new SrvCb());
  BLEService *svc = srv->createService(BLE_SERVICE);
  BLECharacteristic *cfg = svc->createCharacteristic(BLE_CONFIG, BLECharacteristic::PROPERTY_WRITE);
  cfg->setCallbacks(new CfgCb());
  infoChar = svc->createCharacteristic(BLE_INFO, BLECharacteristic::PROPERTY_READ | BLECharacteristic::PROPERTY_NOTIFY);
#if !defined(CONFIG_BT_NIMBLE_ENABLED) && !defined(CONFIG_NIMBLE_ENABLED)
  infoChar->addDescriptor(new BLE2902());   // Bluedroid only: NimBLE adds this itself (a second one broke notify)
#endif
  infoChar->setValue(infoJson().c_str());
  svc->start();
  // Advert = flags + our 128-bit service (21 of 31 bytes); the name goes in the scan response.
  // (Name + 128-bit UUID together don't fit in one 31-byte advert, so phones often missed it.)
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  BLEAdvertisementData ad, sr;
  ad.setFlags(0x06);                        // general discoverable, BLE only
  ad.setCompleteServices(BLEUUID(BLE_SERVICE));
  sr.setName(name);
  adv->setAdvertisementData(ad);
  adv->setScanResponseData(sr);
  adv->setScanResponse(true);
  adv->setMinInterval(0xA0);                // ~100-150 ms adverts: still found in a second or two, fewer current bursts
  adv->setMaxInterval(0xF0);
  BLEDevice::startAdvertising();
}
void bleStop() { BLEDevice::deinit(false); infoChar = nullptr; bleActive = false; delay(50); brownoutOn(); }

String *cfgField(const String &k) {
  if (k == "ssid") return &cfgSsid; if (k == "pass") return &cfgPass; if (k == "key") return &cfgKey;
  if (k == "db") return &cfgDb; if (k == "tok") return &cfgTok; if (k == "uid") return &cfgUid;
  if (k == "name") return &cfgName; return nullptr;
}

// returns false when pairing should end
bool handleBle(const String &m, bool &wifiKeep) {
  if (m == "exit") return false;
  if (m == "save" && bleOnly) {              // Bluetooth-only: nothing to test
    saveConfig(); wifiDown(); wifiKeep = false;
    lastResult = nowUnix() >= TIME_MIN ? "ok" : "no_time";
    blink(3, 60, 80); pushInfo();
    return true;
  }
  if (m == "save") {
    saveConfig(); idToken = ""; wifiDown();
    lastResult = "testing"; pushInfo();
    if (!wifiUp()) lastResult = "wifi_failed";
    else if (!getToken()) lastResult = "account_failed";
    else { syncTime(); lastResult = reportState() ? "ok" : "database_failed"; }
    wifiKeep = lastResult == "ok";
    blink(lastResult == "ok" ? 3 : 6, 60, 80);
    pushInfo();
    return true;
  }
  if (m == "drop") { if (dispense()) scheduleNext(true); pushInfo(); return true; }
  if (m == "testdrop") {                     // drop one but keep the dose schedule as it was
    uint32_t keep = nextDue; dispense(); nextDue = keep; saveState(); pushInfo(); return true;
  }
  if (m == "status") { pushInfo(); return true; }
  if (m.startsWith("mode=")) { bleOnly = m.substring(5) == "ble"; return true; }   // stored on "save"
  if (m.startsWith("time=")) {               // phone's clock (unix s, UTC); needed in Bluetooth-only mode
    uint32_t t = strtoul(m.substring(5).c_str(), nullptr, 10);
    if (rtcOk && t > TIME_MIN && labs((long)(t - nowUnix())) > 2) rtc.adjust(DateTime(t));
    if (t > TIME_MIN) clockEstimated = false;
    if (nextDue < TIME_MIN) scheduleNext(false);
    pushInfo(); return true;
  }
  if (m.startsWith("interval=")) {
    int v = m.substring(9).toInt(); if (v >= 1 && v <= 120) { intervalDays = v; rescheduleForInterval(); }
    pushInfo(); return true;
  }
  if (m.startsWith("testmin=")) {          // test mode: drop every N minutes (2-1440), 0 = back to days
    int v = m.substring(8).toInt();
    if (v == 0 || (v >= 2 && v <= 1440)) { testMinutes = v; prefs.putUShort("tmin", testMinutes); rescheduleForInterval(); }
    pushInfo(); return true;
  }
  if (m.startsWith("skipmonths=")) {        // months with no drops: bit mask, bit 0 = January
    skipMonths = m.substring(11).toInt() & 0x0FFF; prefs.putUShort("skipm", skipMonths);
    rescheduleForInterval(); pushInfo(); return true;
  }
  if (m.startsWith("refill=")) { refilled(m.substring(7).toInt()); pushInfo(); return true; }
  if (m == "forget") {                       // wipe Wi-Fi + account (doses and schedule are kept)
    cfgSsid = cfgPass = cfgKey = cfgDb = cfgTok = cfgUid = ""; bleOnly = 0; saveConfig(); lastResult = "forgotten"; pushInfo(); return true;
  }
  int eq = m.indexOf('=');
  if (eq > 0) {
    bool append = m[eq - 1] == '+';
    String k = m.substring(0, append ? eq - 1 : eq);
    String *f = cfgField(k);
    if (f) { if (append) *f += m.substring(eq + 1); else *f = m.substring(eq + 1); }
    if (k == "name") { cfgName = cfgName.substring(0, 40); prefs.putString("name", cfgName); pushInfo(); }
  }
  return true;
}

// returns true if the user asked to power off (held the button 3 s, only if OFF_BY_HOLD)
bool pairingMode() {
  Serial.println("[ble] starting Bluetooth window");
  digitalWrite(PIN_LED, HIGH); delay(400); digitalWrite(PIN_LED, LOW);   // 1 long flash = Bluetooth starting
  crumb("ble0");
  bleStart();
  crumb("ble1 v" + String(batteryVolts(), 2));
  Serial.printf("[ble] advertising as Dispenser-%s\n", devId.substring(devId.length() - 4).c_str());
  uint32_t t0 = millis(), lastSync = 0, ledT = 0;
  bool wifiKeep = false, powerOff = false;
  if (cloudReady()) { wifiKeep = cloudSync(true); lastSync = millis(); }
  while (millis() - t0 < PAIR_MS) {
    // LED: short flash once a second
    if (bleConnected) { digitalWrite(PIN_LED, HIGH); t0 = millis(); }   // solid light + window stays open while connected
    else { uint32_t ph = (millis() - ledT) % 1000; digitalWrite(PIN_LED, ph < 80 ? HIGH : LOW); }
    BleMsg m;
    if (xQueueReceive(bleQ, &m, 0) == pdTRUE) { { String l(m.s); bool secret = l.startsWith("pass") || l.startsWith("tok") || l.startsWith("key");
      Serial.printf("[ble] got: %s\n", secret ? (l.substring(0, l.indexOf('=') + 1) + "***").c_str() : l.substring(0, 40).c_str()); } t0 = millis(); if (!handleBle(String(m.s), wifiKeep)) break; }
    if (digitalRead(PIN_BUTTON) == LOW) {
      uint32_t p0 = millis();
      while (digitalRead(PIN_BUTTON) == LOW && millis() - p0 < HOLD_MS) delay(5);
      uint32_t held = millis() - p0;
      if (held >= HOLD_MS && OFF_BY_HOLD) { powerOff = true; break; }
      if (held > 40) break;                  // short press: end pairing
    }
    if (wifiKeep && millis() - lastSync > PAIR_SYNC_MS) {
      cloudSync(true); lastSync = millis();
      if (WiFi.status() != WL_CONNECTED) wifiKeep = false;
      pushInfo();
    }
    if (doseIfDue()) { if (wifiKeep) cloudSync(true); pushInfo(); }
    delay(10);
  }
  digitalWrite(PIN_LED, LOW);
  crumb(String("bleEnd ") + (millis() - t0) / 1000 + "s c" + (int)bleConnected);
  bleStop();
  wifiDown();
  return powerOff;
}

// ---------------- bench mode (USB from a computer) ----------------
void logState(const char *tag) {
  Serial.printf("[%s] fw=%s id=%s powered=%d mode=%s rtc=%d time=%lu next_due=%lu left=%d/%d fault=%d batt=%.2fV button=%s home=%s\n",
                tag, FW_VERSION, devId.c_str(), powered, bleOnly ? "ble" : "cloud", rtcOk, (unsigned long)nowUnix(),
                (unsigned long)nextDue, SLOTS - dosesGiven, SLOTS, fault, batteryVolts(),
                digitalRead(PIN_BUTTON) == LOW ? "pressed" : "up", atHome() ? "yes" : "no");
}

void benchMode(esp_sleep_wakeup_cause_t why, const String &lastLog) {
  delay(1500);                               // time for the PC console to attach
  Serial.printf("\n[bench] log from batteries (r=reset reason: 1 power-on, 3 software, 4 crash, 6/7 watchdog, 9 brownout;\n"
                "        w=wake: 0 none, 4 timer, 7 button):\n[bench] %s\n", lastLog.length() ? lastLog.c_str() : "(empty)");
  prefs.putString("dbg", "");
  Serial.printf("\n[bench] USB power: staying awake with Bluetooth on (wake cause %d)\n", (int)why);
  powered = 1; saveState();
  for (;;) {
    logState("bench");
    pairingMode();                           // returns after 10 min, a short press, a 3 s hold or "exit" from the app
    Serial.println("[bench] Bluetooth window ended, restarting it");
    delay(500);
  }
}

// ---------------- sleep ----------------
const gpio_num_t HELD[] = {GPIO_NUM_4, GPIO_NUM_5, GPIO_NUM_6, GPIO_NUM_7, GPIO_NUM_10, GPIO_NUM_20};

void goSleep(uint32_t secs) {               // secs 0 = button only
  crumb(String("sleep") + secs);
  if (nowUnix() >= TIME_MIN) prefs.putULong("seen", nowUnix());   // last known time, for after a battery swap
  rtcOff();
  motorOff();
  digitalWrite(PIN_LED, LOW);
  for (auto g : HELD) gpio_hold_en(g);      // keep motor, LED and clock power LOW while asleep
  gpio_deep_sleep_hold_en();
  while (digitalRead(PIN_BUTTON) == LOW) delay(10);   // don't wake straight back up on a held button
  delay(50);
  if (secs) esp_sleep_enable_timer_wakeup((uint64_t)secs * 1000000ULL);
  esp_deep_sleep_enable_gpio_wakeup(1ULL << PIN_BUTTON, ESP_GPIO_WAKEUP_GPIO_LOW);
  esp_deep_sleep_start();
}

void sleepUntilNext() {
  if (!powered) goSleep(0);
  uint32_t n = nowUnix();
  uint32_t s = bleOnly ? 24UL * 3600UL : (uint32_t)checkinHours * 3600UL;   // Bluetooth-only only wakes for doses
  if (n >= TIME_MIN && nextDue > n && nextDue - n < s) s = nextDue - n + 2;
  if (s < 30) s = 30;
  goSleep(s);
}

// button pressed at wake: returns ms held. Light: dark up to 5 s, solid from 5 s ("let go = Bluetooth"),
// fast flicker from 10 s ("let go = factory reset").
uint32_t pressLength() {
  uint32_t t0 = millis();
  while (digitalRead(PIN_BUTTON) == LOW) {
    uint32_t h = millis() - t0;
    if (h >= RESET_HOLD_MS) digitalWrite(PIN_LED, (h / 80) % 2);
    else if (h >= BT_HOLD_MS) digitalWrite(PIN_LED, HIGH);
    else if (h >= HOLD_MS && OFF_BY_HOLD) digitalWrite(PIN_LED, HIGH);
    if (h > 20000) break;                    // stuck button: stop waiting
    delay(5);
  }
  digitalWrite(PIN_LED, LOW);
  return millis() - t0;
}

// Factory reset: wipes Wi-Fi, account, name, mode, dose count and schedule. Keeps the last known time
// (so the clock survives) and stays ON. The schedule starts again when the phone sets it up.
void factoryReset() {
  Serial.println("[reset] factory reset");
  uint32_t seen = nowUnix() >= TIME_MIN ? nowUnix() : prefs.getULong("seen", 0);
  prefs.clear();
  if (seen >= TIME_MIN) prefs.putULong("seen", seen);
  prefs.putUChar("pwr", 1);
  blink(10, 40, 40);                         // 10 fast blinks = reset done
  prefs.end();
  delay(200);
  ESP.restart();                             // starts like new (2 blinks = on)
}

void powerOn() {
  powered = 1; saveState();
  digitalWrite(PIN_LED, LOW); delay(300); blink(2, 150, 150);
  scheduleNext(false);                      // a dose that came due while off drops 2 minutes later
}
void powerOff() {
  powered = 0; saveState();
  digitalWrite(PIN_LED, HIGH); delay(1000); digitalWrite(PIN_LED, LOW);
  cloudSync(false);                         // tell the app it's off
  goSleep(0);
}

// ---------------- USB power mode (board rev 2) ----------------
// On USB power: stay awake. With Wi-Fi set up, stay connected and sync every 30 s (live control and alerts
// from anywhere). Doses still drop on schedule. The button works as usual (5 s = Bluetooth, 10 s = reset).
// Unplug USB -> back to battery behaviour (deep sleep). A plug-in on batteries is noticed at the next wake
// (GPIO21 can't wake the C3 from deep sleep).
const uint32_t USB_SYNC_MS = 30000;
void factoryReset();
void usbMode() {
  Serial.println("[usb] USB power: staying awake");
  crumb("usb");
  if (!powered) { powered = 1; saveState(); }
  blink(2, 100, 100);
  if (rtcOk) { rtc.disable32K(); rtc.writeSqwPinMode(DS3231_OFF); }
  scheduleNext(false);
  uint32_t lastSync = 0, gone = 0;
  for (;;) {
    if (cloudReady() && (lastSync == 0 || millis() - lastSync > USB_SYNC_MS)) {
      cloudSync(true); lastSync = millis();
    }
    if (doseIfDue() && cloudReady()) cloudSync(true);
    if (digitalRead(PIN_BUTTON) == LOW) {
      uint32_t p = pressLength();
      if (p >= RESET_HOLD_MS) factoryReset();
      else if (p >= BT_HOLD_MS) { wifiDown(); pairingMode(); lastSync = 0; }
      else blink(2, 60, 150);
    }
    if (!usbPowered()) { if (!gone) gone = millis(); else if (millis() - gone > 2000) break; }
    else gone = 0;
    delay(50);
  }
  Serial.println("[usb] USB unplugged: back to battery mode");
  if (cloudReady()) cloudSync(false); else wifiDown();
  sleepUntilNext();
}

void setup() {
  setCpuFrequencyMhz(80);                    // 80 MHz is plenty and draws less (helps the 3.3 V rail when the radio is on)
  Serial.begin(115200);                      // USB log (only when USB is plugged in): helps when something doesn't work
  for (auto g : HELD) gpio_hold_dis(g);
  pinMode(PIN_AIN1, OUTPUT); pinMode(PIN_AIN2, OUTPUT); pinMode(PIN_BIN1, OUTPUT); pinMode(PIN_BIN2, OUTPUT);
  motorOff();
  pinMode(PIN_LED, OUTPUT);
  pinMode(PIN_BUTTON, INPUT);               // external 100k pull-up
  pinMode(PIN_HOME, INPUT);                 // external 100k pull-up
  uint8_t mac[6]; esp_read_mac(mac, ESP_MAC_WIFI_STA);
  char id[20]; snprintf(id, sizeof id, "disp-%02x%02x%02x", mac[3], mac[4], mac[5]);
  devId = id;
  loadState();
  String lastLog = prefs.getString("dbg", "");
  rtcOn();
  rtcOk = rtc.begin();
  // Batteries were out (the clock chip has no coin cell, so it stopped): carry on from the last time we saw,
  // so the dose schedule continues (it only loses the minutes the batteries were out). The phone or the
  // internet corrects it at the next connection.
  if (rtcOk && (rtc.lostPower() || nowUnix() < TIME_MIN)) {
    uint32_t seen = prefs.getULong("seen", 0);
    if (seen >= TIME_MIN) { rtc.adjust(DateTime(seen + 60)); clockEstimated = true; }
  }
  if (!rtcOk) blink(5, 50, 50);

  esp_sleep_wakeup_cause_t why = esp_sleep_get_wakeup_cause();
  bool pairing = false;
  crumb(String("|boot r") + (int)esp_reset_reason() + " w" + (int)why);

  // Bench mode: on USB from a computer (batteries out), stay awake with Bluetooth on and print a log,
  // so setup and testing are easy and we can see what it does. Never happens on batteries.
  uint32_t u0 = millis();
  while (!HWCDC::isPlugged() && millis() - u0 < 600) delay(10);
  if (HWCDC::isPlugged()) benchMode(why, lastLog);
  if (usbPowered()) usbMode();               // never returns (sleeps when unplugged)

  if (why == ESP_SLEEP_WAKEUP_GPIO) {
    uint32_t p = pressLength();
    crumb(String("p") + p + " pw" + powered + " v" + String(batteryVolts(), 2));
    Serial.printf("[wake] button, held %lu ms, powered=%d, mode=%s\n", (unsigned long)p, powered, bleOnly ? "ble" : "cloud");
    // Button (bryan, 2026-12-11): short press = ON, hold 5 s = Bluetooth (setup/changes), hold 10 s = factory reset.
    if (p >= RESET_HOLD_MS) {
      factoryReset();                        // never returns
    } else if (p >= BT_HOLD_MS) {
      if (!powered) powerOn();
      pairing = true;
    } else if (!powered) {
      powerOn();                             // any shorter press turns it on (2 blinks)
    } else if (p >= HOLD_MS && OFF_BY_HOLD) {
      powerOff();                            // never returns
    } else {
      blink(2, 60, 150);                     // already on: 2 quick blinks = "I'm on"
    }
  } else if (why == ESP_SLEEP_WAKEUP_TIMER) {
    if (!powered) goSleep(0);
  } else {                                   // batteries in, USB, reset: back to how it was (a new unit stays OFF)
    if (!powered) { blink(1, 300, 0); goSleep(0); }   // off: 1 long flash, wait for a short press
    blink(2, 100, 100);
    if (rtcOk) { rtc.disable32K(); rtc.writeSqwPinMode(DS3231_OFF); }
    scheduleNext(false);
    // Bluetooth only ever turns on from a button press (bryan, 2026-12-11), never by itself here.
  }

  doseIfDue();
  if (pairing) { if (pairingMode()) powerOff(); }
  else cloudSync(false);
  doseIfDue();
  sleepUntilNext();
}

void loop() {}
