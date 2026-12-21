# Changelog

## 0.1.0 (unreleased)

First release.

- `setup.sh` sets up a device from a computer: backup, privacy settings, a debloat of about 60 Amazon packages, cleanup, app installs with SHA-256 checks, HomeRedirect and the screensaver.
- Settings in `firetv.conf`, with per-device `firetv-<ip>.conf` overrides and the `guest`, `shared` and `minimal` presets. The app catalog `apps.conf` names each app's package, source and the permissions to grant it.
- HomeRedirect opens your launcher instead of Amazon's home, with no flash of the Amazon screen, and remaps the remote's app, Alexa and Live TV buttons to apps, HDMI inputs or keys.
- Aerial Views as the screensaver, at the best quality the screen supports, with your own videos and photos, and a set time before it starts and before the TV sleeps.
- A Docker watchdog for a homelab sets up new devices, restarts HomeRedirect after reboots, keeps apps and settings in sync, and reports each TV's screen, app in front and playback.
- A phone remote page, installable as an app: typing, keys (D-pad, volume, mute, sleep, wake), opening apps, the settings above, Apply again and Update apps. Its JSON API is what the Home Assistant integration [ha-firetv-local](https://github.com/nirbhayagga/ha-firetv-local) uses.
- Notifications through `NOTIFY_URL` (ntfy, a Home Assistant webhook) when a device needs attention.
- `firetv-debloat.sh restore` and the backups undo everything.
- Tested on a Toshiba Fire TV Edition TV (Fire OS 6.7.1.1).
- Phone page: Amazon's quick menu (Inputs, Picture, Sound, Guide, Apps, Profile) and its sleep timer, set and read back, through the remote API.
- Status carries what's playing (title, artist, album, position); `/launch` opens links and deep links, a web link straight in the app that claims its site (YouTube for youtube.com) instead of Android's "Open with" question; `/restart-remote` restarts the TV's remote API.

# Changelog

## 0.1.0 (unreleased)

First release.

- `setup.sh` sets up a device from a computer: backup, privacy settings, a debloat of about 60 Amazon packages, cleanup, app installs with SHA-256 checks, HomeRedirect and the screensaver.
- Settings in `firetv.conf`, with per-device `firetv-<ip>.conf` overrides and the `guest`, `shared` and `minimal` presets. The app catalog `apps.conf` names each app's package, source and the permissions to grant it.
- HomeRedirect opens your launcher instead of Amazon's home, with no flash of the Amazon screen, and remaps the remote's app, Alexa and Live TV buttons to apps, HDMI inputs or keys.
- Aerial Views as the screensaver, at the best quality the screen supports, with your own videos and photos, and a set time before it starts and before the TV sleeps.
- A Docker watchdog for a homelab sets up new devices, restarts HomeRedirect after reboots, keeps apps and settings in sync, and reports each TV's screen, app in front and playback.
- A phone remote page, installable as an app: typing, keys (D-pad, volume, mute, sleep, wake), opening apps, the settings above, Apply again and Update apps. Its JSON API is what the Home Assistant integration [ha-firetv-local](https://github.com/nirbhayagga/ha-firetv-local) uses.
- Notifications through `NOTIFY_URL` (ntfy, a Home Assistant webhook) when a device needs attention.
- `firetv-debloat.sh restore` and the backups undo everything.
- Tested on a Toshiba Fire TV Edition TV (Fire OS 6.7.1.1).
- Phone page: Amazon's quick menu (Inputs, Picture, Sound, Guide, Apps, Profile) and its sleep timer, set and read back, through the remote API.
