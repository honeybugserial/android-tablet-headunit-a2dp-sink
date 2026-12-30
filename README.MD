# Android tablet as a car head unit

** edit: I apparently have 2 repos going... https://github.com/honeybugserial/Magisk-Module-for-Bluetooth-Reciever-AVRCP **

Set up a rooted Android tablet as a car head unit:

- **Bluetooth audio receiver:** the phone streams music to the tablet, which shows the track info, controls and album art, like a car stereo.
- **[LiteDash](https://github.com/IrvingGuerra/litedash)** as the dashboard / launcher.
- **[Open Headunit](https://github.com/andreknieriem/open-headunit)** for Android Auto.

## Overview

| Step | What | Why |
|---|---|---|
| 1 | Tablet must be rooted with Magisk | The Bluetooth module needs it. |
| 2 | Install LiteDash and Open Headunit | The dashboard and Android Auto. |
| 3 | Install the `bt_a2dp_sink` module | Android normally only *sends* Bluetooth audio. The module turns on the receiving side (A2DP sink + AVRCP controller). |
| 4 | Set the Bluetooth AVRCP version to 1.6 (Developer Settings) | Needed for album art over Bluetooth. |
| 5 | Pair the phone, with its media options on | An old pairing doesn't pick up the changes. |

## Requirements

- A tablet with an **unlocked bootloader**, rooted with **Magisk**.
  - Magisk **v20.4+** to install the module.
  - Magisk **v28+** for the module's **Action** button (switching modes). On older Magisk, it always boots in receiver mode.
- A PC with **adb** (USB debugging) for the troubleshooting scripts.

> **Magisk root access:** newer Magisk versions don't show a pop-up when an app asks for root. Grant each app by hand in **Magisk → Superuser**, including **Shell** for the adb scripts.

> **Note:** the steps below assume the tablet is already rooted. After installing, LiteDash and Open Headunit both need to be configured: see each project's page.

## Before you start: install the apps

Download the latest APK of each app from its releases page and install it on the tablet (open the APK on the tablet, or run `adb install <file>.apk` from a PC):

- **LiteDash:** [github.com/IrvingGuerra/litedash/releases](https://github.com/IrvingGuerra/litedash/releases)
- **Open Headunit:** [github.com/andreknieriem/open-headunit/releases](https://github.com/andreknieriem/open-headunit/releases) (the file is named `com.andrerinas.headunitrevived_<version>.apk`, see [below](#open-headunit))

The Bluetooth module (`bluetooth_a2dp_avrcp_SINK/bt_a2dp_sink_v2.6.zip`) is in this repo and is installed in [section 1](#1-bluetooth-receiver-module).

## 1. Bluetooth receiver module

Install `bluetooth_a2dp_avrcp_SINK/bt_a2dp_sink_v2.6.zip`:

1. **Magisk → Modules → Install from storage** → pick the zip → reboot. A new install starts in receiver (**SINK**) mode.
2. Forget the pairing on **both** devices, then pair again **starting from the phone**.
   On the phone (the sending device), open the tablet's **paired device details** (the gear next to it, with the toggles) and turn on every media option. The names vary by Android version, but **Media audio** and **HD audio** should both be on.
3. Play music on the phone. It should come out of the tablet.

To switch between receiving audio (**SINK**) and regular Bluetooth (**NORMAL**, for headphones and speakers), tap **Action** on the module in **Magisk → Modules**. The tablet can't do both at once.

### Supported Android versions

| Android | How it works | Switching modes |
|---|---|---|
| 7 and older | Not supported | – |
| 8 – 11 | Overlay mounted at boot | Tap Action, then **reboot** |
| 12 | Settings changed while running | Applies right away |
| 13 and newer | Bluetooth profile props + settings changed while running | Applies right away |

**Tested on:**
- **Android 14** (LineageOS 21 GSI): audio, track info, controls and album art over Bluetooth all work.
- **Android 14** (stock Lenovo K11): audio, track info and controls work.
- **Android 10** (stock MediaTek firmware): audio, track info and controls work. No album art, because Android 10 can't receive it. It doesn't reconnect by itself either: turn on **Media audio** for the phone in the tablet's Bluetooth settings each time.

See [`bluetooth_a2dp_avrcp_SINK/README_bluetooth.md`](bluetooth_a2dp_avrcp_SINK/README_bluetooth.md) for checking, troubleshooting and the PowerShell scripts.

## 2. Bluetooth versions (Developer options)

To show Developer options: **Settings → About phone/tablet**, tap **Build number** 7 times. It then appears under **Settings → System → Developer options**.

Set these on **both** the phone and the tablet:

- **Bluetooth AVRCP version: 1.6.** Album art over Bluetooth needs it.
- **Bluetooth MAP version:** this is for text messages, so it shouldn't matter for audio. The setup was tested with **1.4**. Older Android versions (like Android 10) don't have this setting.

After changing a version, turn Bluetooth off and on, then forget the pairing on both devices and pair again. The phone remembers what the tablet supported when they paired.

## 3. Pairing

Pair **after** the module is installed (and the tablet rebooted) and the Bluetooth versions are set. The phone remembers what the tablet supported when they paired, so an old pairing won't pick up the changes.

1. **Forget the old pairing on both devices.** On the tablet, also check "Previously connected devices".
2. Turn Bluetooth off and on on both devices.
3. On the tablet, open **Settings → Connected devices → Pair new device** and leave that screen open, so the phone can find it.
4. Pair **from the phone**.
5. **Turn on the media options on the phone.** Open the tablet's **paired device details** on the phone (the gear next to it, with the toggles) and turn on every media option. The names vary by Android version, but **Media audio** and **HD audio** should both be on.
6. Play music on the phone. It should come out of the tablet.

Pair again like this after any change to the module, the mode or the Bluetooth versions. If the phone connects and drops right away, check that the module is in **SINK** mode: in **NORMAL** mode that's expected.

## 4. App notes

### LiteDash

[LiteDash](https://github.com/IrvingGuerra/litedash) is the dashboard. It shows the music from the Bluetooth receiver with track info and controls.

**Album art:** the tablet receives the album art over Bluetooth, but LiteDash doesn't read it yet. A fix has been sent to the developer. Until it's in a release, LiteDash looks covers up online by song name, so:
- the tablet needs internet, and only songs in its catalog get art;
- if LiteDash was opened before the module was in SINK mode (for example right after switching modes), it skips the lookup. **Force stop** LiteDash and open it again.

### Open Headunit

[Open Headunit](https://github.com/andreknieriem/open-headunit) turns the tablet into an Android Auto head unit.

> **Open Headunit or Headunit Revived?** They're the same app. It was renamed to Open Headunit in v3.2.3 to avoid confusion with Headunit Reloaded, but its package ID is still `headunitrevived`, so the release APKs are still named `com.andrerinas.headunitrevived_<version>.apk`.

- **Wired:** no root needed. The tablet needs USB host mode.
- **Wireless:** see the project's page for the options.


[![Hits](https://hits.sh/github.com/honeybugserial/android-tablet-headunit-a2dp-sink.svg)](https://hits.sh/github.com/honeybugserial/android-tablet-headunit-a2dp-sink/)
