# Tablet Dispenser app: setup

Your own Android app for the v2 Wi-Fi dispenser. It replaces Blynk.

**Bluetooth is the normal mode.** Bluetooth only turns on when you hold the dispenser's button 5 s,
to set it up or change something. The rest of the time the radio is off and it just doses.
Wi-Fi + alerts is optional, for watching it away from home.

**Two modes, picked per dispenser when you add it (Bluetooth is the default):**

| | Bluetooth only | Wi-Fi + alerts |
|---|---|---|
| Account / cloud needed | No | Your own free Firebase project |
| See status, Drop now, Test drop, Refilled, dose interval | When you're near it: hold its button 5 s, open it in the app | From anywhere |
| Alerts (low, empty, jam, battery) | No (the app shows what it read last time) | Yes |
| Battery use | Lowest (only wakes for doses) | A bit more (checks in every 6 h) |
| Clock | Set from your phone every time it connects | Internet time |

For Bluetooth only, skip steps 1 and 3 below: the app opens straight on your dispenser list.
After a battery change the clock chip restarts (the board has no coin cell): the dispenser carries on from the last
time it saved, so the schedule only slips by the minutes the batteries were out. Your phone sets the exact time
the next time you connect. You don't need to connect after a battery change.

- **App** (`app/`, Flutter): shows each dispenser (tablets left, battery, next dose, last drop),
  lets you **Drop now**, mark **Refilled**, change the **dose interval**, **check-in time** and **name**,
  adds new dispensers over **Bluetooth**, and sends phone notifications (tablet dropped, 2 left, empty,
  jam, low battery, stopped checking in).
- **Cloud**: your own free **Firebase** project (Spark plan, no card). Only your account can read or write your data.
- **Firmware** (`firmware/tablet_dispenser_app/`): no passwords in the code. Wi-Fi and your account are sent from the app.

![home](docs/screenshot_home.png) ![device](docs/screenshot_device.png)

## How it fits together

```
 phone app  --(HTTPS)-->  Firebase Realtime Database  <--(HTTPS, every 6 h)--  dispenser
     \__________________ Bluetooth, only while pairing ___________________/
```

The dispenser sleeps to save the AAs and checks in every 6 hours (1 to 24, set in the app).
So **Drop now / Refilled / settings run at the next check-in**. To make it happen right away,
**hold the front button 5 s** (light goes solid): it syncs at once and then every 30 s while Bluetooth is on.

## The front button (only power and Bluetooth)

Hold the button and watch the light: it stays dark until 5 s, goes **solid** at 5 s, and starts **flickering** at 10 s.
What happens depends on when you let go.

| Do this | What happens | Light |
|---|---|---|
| Short press while off | Turns **on**. A dose that came due while it was off drops 2 minutes later. | 2 blinks |
| Short press while on | Nothing changes (it shows it's on) | 2 quick blinks |
| Hold 5 s (light goes solid), let go | **Bluetooth on** for 10 minutes (turns it on too if it was off). Stays open while the phone is connected. | blinks once a second, solid = connected |
| Hold 10 s (light flickers), let go | **Factory reset**: wipes Wi-Fi, account, name, mode, tablet count and dose schedule. Stays on; set it up again in the app (delete the old entry there first). | 10 fast blinks, then 2 |
| Short press while Bluetooth is on | Ends Bluetooth early | stops |

**USB power (board rev 2 only, flash the `_rev2_` .bin):** with USB plugged in it stays awake; if Wi-Fi + account is set up it stays online and syncs every 30 s, so you can control it and get alerts from anywhere. The app shows "USB power" instead of battery %. Unplug and it goes back to battery mode (deep sleep, Bluetooth only after the 5 s hold). Plugging USB in while on batteries is noticed at the next wake-up (or press the button).

**No drops in some months** (e.g. winter, AC off): Settings > "Don't drop in these months". A drop that falls in one moves to the 1st of the next allowed month.

**Test mode** (testing only): in the app, open the dispenser > Settings > Test mode, and set "drop every N minutes". Turn it off when you're done.

There is no off button (like most battery gadgets): take the batteries out to stop it completely.

A brand-new dispenser starts **off**: batteries in gives 1 long flash, then short-press to turn it on.
After a battery swap it carries on as before. Bluetooth never turns on by itself: hold the button 5 s.
Other lights: 3 fast = Wi-Fi + account OK, 6 fast = setup failed, 5 fast at start = clock chip not found.

---

## 1. Make your Firebase project (once, about 10 minutes, on a computer)

1. Go to **console.firebase.google.com**, sign in with a Google account, **Create a project**
   (any name, e.g. `tablet-dispenser`). Google Analytics: off.
2. **Build > Authentication > Get started > Sign-in method > Email/Password > Enable > Save.**
3. **Build > Realtime Database > Create database**, pick the location nearest you, start in **locked mode**.
4. In the database, open the **Rules** tab, replace everything with the contents of
   [`database.rules.json`](database.rules.json), **Publish**.
5. Copy the **database URL** shown at the top of the Data tab
   (like `https://tablet-dispenser-default-rtdb.firebaseio.com`).
6. **Project settings** (gear icon) **> General > Web API Key**: copy it (starts with `AIza`).
   If it says there is no API key yet, click **Add app > Web (</>)**, any nickname, Register; the key appears.

Keep these two values for step 3.

## 2. Install the app on your phone

- **Built by GitHub**: open the repo's **Releases > Latest build** on your phone, tap `TabletDispenser.apk`.
  Android asks to allow installs from your browser: allow it, then **Install**.
  A new build installs over the old one and keeps your sign-in.
- Or build it yourself: install Flutter, then `cd app && flutter build apk --release`.

## 3. Optional: Wi-Fi + alerts account

Only if you want to watch it away from home. App menu (top right) > **Optional: Wi-Fi + alerts away from home**:
1. Paste the **Web API key** and **database URL**.
2. Type your email and a password, tap **Create account (first time)**. Next time use **Sign in**.
3. Allow notifications when asked.

## 4. Put the new firmware on the board (once)

Batteries **out** first (board limit: never USB and AAs together). Lower the bottom cover tray, plug USB-C into the board.

**Easiest, no Arduino install** (Chrome or Edge on a PC):
1. Download `dispenser_firmware_7slot_full.bin` (7-slot carousel; `..._9slot_...` for the 9-slot one) from the same **Latest build** release.
2. Open **https://espressif.github.io/esptool-js/**, Baudrate 460800, **Connect**, pick the USB serial port.
3. Flash Address `0x0`, choose that .bin file, **Program**. When it's done, unplug USB.
4. If Connect can't find the board: unplug, hold the board's **BOOT** button, plug USB in, release, try again.

**Arduino IDE instead**: install "esp32 by Espressif" **version 3.x, not 4.x** (Boards Manager) and the libraries **RTClib** and
**ArduinoJson** (Library Manager). Board **ESP32C3 Dev Module**, **USB CDC On Boot: Enabled**,
**Partition Scheme: Huge APP (3MB No OTA/1MB SPIFFS)**. Open `firmware/tablet_dispenser_app/tablet_dispenser_app.ino`, Upload.

## 5. Add the dispenser in the app

1. Batteries in (1 long flash: a new dispenser starts off). Hold the front button 5 s until the light goes solid, then let go: it turns on and the light blinks once a second (Bluetooth on for 10 minutes).
2. App: **Add dispenser**, allow Bluetooth. Tap the `Dispenser-xxxx` that shows up.
3. Give it a name and pick **Bluetooth only** or **Wi-Fi + alerts**.
   Wi-Fi: type your **2.4 GHz** Wi-Fi name and password, **Connect dispenser**.
   It joins Wi-Fi, signs in and checks in (about 20 s). Three fast blinks = done.
   Bluetooth only: tap **Connect dispenser**; it takes the phone's clock and is done at once.
4. Optional: **Test drop** while still connected. Then **Done**.
5. Load the carousel (7 tablets on the 7-slot carousel) and tap **Refilled** (choose how many tablets you loaded).

Changing Wi-Fi or switching modes later: hold the button 5 s and do **Add dispenser** again. Same dispenser, same doses.

**Bench mode:** on USB from a computer (batteries out) it stays awake with Bluetooth on and prints a log at 115200 (esptool-js Console). Easiest way to set it up or test it.

**Using a Bluetooth-only dispenser:** hold its button 5 s until the light goes solid, let go (a blink every second; solid light = connected), open it in the app. The app retries the connection by itself and connects automatically when only one dispenser is nearby.
It connects, sets the clock and shows live status. **Drop now** restarts the dose count from that drop;
**Test drop** drops one without changing the schedule. Leaving the screen ends the Bluetooth window (or it ends after 5 minutes).

---

## Good to know

- **Dosing**: one tablet every 30 days (1 to 90, set in the app) counted from the last drop.
  The schedule is kept in flash and the clock chip keeps time, so a battery swap doesn't reset it.
  Changing the interval counts from the last drop.
- **Notifications** come from the app checking Firebase about once an hour in the background,
  so they can arrive up to an hour (plus the dispenser's check-in time) after the event.
  If you don't get any, check that Android battery saving isn't restricting the app
  (Settings > Apps > Dispenser > Battery > Unrestricted).
- **Battery %** is an estimate for 4 x AA (6.2 V full, 5.0 V = low).
- **Cost**: Firebase Spark plan is free. The dispenser uses a few KB a day.
- **Security**: the dispenser stores your app sign-in (a Firebase refresh token, not your password).
  Changing your password in Firebase cancels it; then pair the dispenser again.
  HTTPS from the dispenser doesn't check certificates (keeps it simple on a home network).
- **Licence note**: the Bluetooth library (flutter_blue_plus) is free for personal use. If you ever sell
  these, it needs their commercial licence, or a swap to another Bluetooth library.

## Data layout (for reference)

```
/users/<your uid>/devices/<disp-xxxxxx>/
    state   written by the dispenser: name, left, slots, battery_v, status (OK, Low battery, Empty, Jam, Off),
            fault, on, next_due, last_drop, device_time (unix s), interval_days, checkin_hours, fw, rssi, last_seen (ms)
    cmd     written by the app, removed by the dispenser when done:
            drop, refill (tablets loaded), interval_days, checkin_hours, name
```

Bluetooth (pairing only): service `6e1a0001-7d3c-4f5b-9a20-d15c0ffee001`;
write `...0002` with `key=value` lines (`ssid`, `pass`, `name`, `key`, `db`, `uid`, `tok`, long values continue with `key+=`),
then `save`; also `mode=ble|cloud` (before `save`), `time=<unix s>`, `interval=N`, `drop`, `testdrop`, `refill=N`, `status`, `forget`, `exit`. Read/notify `...0003` = JSON status with `result`.

**Untested on hardware**: the firmware has not run on the real board yet (the board is on its way).
Bench-test with the dose interval set to 1 day first.
