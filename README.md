# firetv-reclaim

Take back an Amazon Fire TV device (a Fire TV Edition TV or a Fire TV Stick) over ADB, without root:

- debloat Fire OS
- swap Amazon's home screen for your own launcher (Projectivy by default, or [Reclaim Launcher](https://github.com/nirbhayagga/reclaim-launcher)), with no flash of the Amazon screen
- remap the remote's app buttons to the apps you actually use
- replace Amazon's screensaver, which keeps asking you to personalize it or sign in
- type on the TV and open apps from a phone, without Amazon's app

Set a device up once from a computer with `setup.sh`, or let a Docker container on a homelab set up new devices and keep them running.

![A Toshiba Fire TV Edition after setup: the Home button opens Reclaim Launcher instead of Amazon's home](docs/home-reclaim.png)

This project isn't affiliated with Amazon. It changes system settings and disables system packages over ADB; everything is reversible, but use it at your own risk.

What setup does to a device:

- **Backup:** saves the package list, `getprop` and every Fire OS setting before changing anything, and the APKs of any app it uninstalls.
- **Privacy:** limits ad tracking and turns off interest-based ads and usage-data collection.
- **Debloat:** disables up to about 60 Amazon packages: telemetry and logging, ads and sponsored rows, shopping, the content recognition that fingerprints what's on screen (HDMI inputs included), the backup of Wi-Fi passwords to Amazon, the Alexa extras, Prime Video, Freevee, Music, Photos, Silk, Games, Kids, tutorials, forced-update prompts. Packages Fire OS marks as protected are blocked from running in the background instead.
- **Cleanup:** turns animations and featured-content autoplay off, and uninstalls the preinstalled apps you list in `REMOVE` (none by default).
- **Apps:** installs the apps you list from their releases, after checking SHA-256 checksums: Projectivy Launcher, Wholphin (Jellyfin), TV Bro (browser) and Aerial Views (screensaver) by default. Apps that only exist on the Amazon Appstore get their Appstore page opened instead.
- **Redirect:** starts HomeRedirect, which opens your launcher instead of Amazon's home and remaps the remote's app buttons.
- **Screensaver:** makes Aerial Views the screensaver, at the best quality the screen supports, and copies your own videos and photos to the device.

Nothing is deleted from the system partition. Everything can be undone (see Undo).

## Tested devices

| Device | Fire OS | Debloat | HomeRedirect | Buttons | Screensaver |
|---|---|---|---|---|---|
| Toshiba 43LF621U19 Fire TV Edition (AFTKMST12) | 6.7.1.1 (Android 7.1) | yes | yes | yes | yes, 4K |
| Fire TV Stick 4K Max (AFTKRT) | 8.1.8.6 (Android 11) | not set up yet | not tried yet | | |

Notes on other devices:

- **Fire OS 6 devices**, such as the Fire TV Stick 4K (2018), should work as-is.
- **Fire OS 7 and 8** (Android 9 and 11): the debloat works, since missing packages are skipped, and its lists include the Fire OS 7 and 8 packages. HomeRedirect handles Android 11's way of starting apps, but the home redirect and the app buttons haven't been tried there yet. Projectivy's own accessibility override may already work there. The screensaver also sets the extra settings Aerial Views needs on Fire OS 7.6 and 8.1.
- **Vega OS** (Fire TV Stick 4K Select, 2025) isn't Android, so none of this applies.

## Settings

Everything you might want to change is in `firetv.conf`:

| Setting | Default | What it does |
|---|---|---|
| `PRESET` | empty | a ready-made setup from `presets/`, see Presets |
| `APPS` | `projectivy wholphin tvbro aerialviews` | apps to install, by name from `apps.conf` |
| `APPSTORE` | empty | Appstore apps to open for you to press Get, e.g. `youtube disneyplus` |
| `APPSTORE_WAIT_SEC` | `180` | how long setup waits for each Appstore install |
| `HOME_APP` | `projectivy` | what the Home button opens; empty keeps Amazon's home |
| `BUTTONS` | `APP_1=disneyplus APP_2=jellyfin APP_3=youtube APP_4=wholphin` | what the remote's app buttons open; empty keeps them stock |
| `REMOVE` | empty | preinstalled apps to uninstall, e.g. `netflix max starz appletv`; their APKs are saved for restore |
| `KEEP` | empty | packages the debloat should leave alone, e.g. `com.amazon.avod com.amazon.avl.ftv` (Prime Video) |
| `ALEXA` | `off` | `off` disables the Alexa extras (media control, alerts, timers and alarms, notifications, voice skills); `on` keeps them |
| `ANIMATION_SCALE` | `0` | 0 off, 0.5 fast, 1 normal |
| `SCREENSAVER_START_MIN` | `5` | minutes idle before the screensaver starts |
| `SCREENSAVER_RUN_SEC` | `60` | seconds it plays before the device sleeps, `0` for never |
| `SCREENSAVER_QUALITY` | `auto` | or `VIDEO_1080_H264`, `VIDEO_1080_SDR`, `VIDEO_4K_SDR`, `VIDEO_4K_HDR` |
| `SCREENSAVER_SOURCES` | `apple amazon comm1 comm2 local` | streamed sets, and `local` for your own media |
| `MEDIA_RESERVE_MB` | `1024` | free space to leave on the device when copying your media |

To change a setting for one device only, put that line in `firetv-<ip>.conf`. With Docker, both files go in the `config/` folder.

### Presets

A preset sets the apps and buttons for a kind of device. Set `PRESET` in `firetv-<ip>.conf` to use one for a single device; lines in that file still override the preset.

| Preset | For | Apps | Buttons |
|---|---|---|---|
| none | the defaults above | Projectivy, Wholphin, TV Bro, Aerial Views | Disney+, Jellyfin, YouTube, Wholphin |
| `guest` | a guest room; no Amazon account needed | Projectivy, SmartTube, Jellyfin, Wholphin, TV Bro, Aerial Views | TV Bro, Jellyfin, SmartTube, Wholphin |
| `shared` | a shared family device; needs an Amazon account | Aerial Views; keeps Amazon's home and Prime Video; opens the Appstore for YouTube, Netflix and Disney+ | stock |
| `minimal` | debloat and screensaver only | Aerial Views | stock, and Amazon's home stays |

Your own presets go in `presets/`, or `config/presets/` with Docker.

The `guest` preset installs everything from GitHub, so the device works signed out of Amazon. YouTube runs in SmartTube, which needs no sign-in and shows no ads. A signed-out device can't install or update Appstore apps. Signing an already-registered device out hasn't been tested with this project yet.

### Apps

`apps.conf` lists the apps the settings can name, with each one's package and where it comes from:

- **From GitHub releases**, checked against GitHub's SHA-256:
  - home, media and streaming: `projectivy`, `ltvlauncher` (open-source launcher), `wholphin`, `jellyfin`, `smarttube`, `smarttwitch` (Twitch, no ads), `aerialviews`, `immichframe` (Immich photo frame)
  - players: `justplayer`, `mpv`, `nova`
  - tools: `tvbro` (browser), `materialfiles` (SMB, SFTP and WebDAV shares), `localsend` (files from a phone or computer), `airplay` (plays videos sent from an iPhone; no screen mirroring)
  - game streaming: `moonlight`, `artemis` (for the Apollo host)
  - Android 8 and newer (Fire OS 7+): `tailscale`, `keymapper`; older devices skip them
- **From the project's own server**, checked against its `.sha256` file: `kodi`, `vlc`
- **Appstore only:** `youtube`, `netflix`, `disneyplus`, `max`, `appletv`, `starz`, `peacock`, `plex`, `emby`, `spotify`, `twitch`, `downloader`
- **Built in:** `primevideo`

Amazon has no download API and Appstore APKs can't be redistributed, so for apps in `APPSTORE` setup opens the app's Appstore page and waits for you to press Get. That needs an Amazon account on the device.

To add an app, add a line to `apps.conf` with its name, package and source, then any options: `grant=` lists permissions to grant after installing (e.g. `grant=READ_EXTERNAL_STORAGE`), and `sdk=` is the lowest Android API level it installs on, so older devices skip it instead of failing. A few apps have notes there, e.g. LocalSend has open issues with remote use on Fire TV.

## Set up a device

On the device, turn on Settings > My Fire TV > Developer options > ADB debugging. The first time a computer or container connects, the device asks "Allow USB debugging?": tick "Always allow" and press OK.

Setup then:

1. backs up the package list and settings
2. runs the debloat, saving the APKs of apps it uninstalls
3. installs the apps, after checking there's room
4. opens the Appstore page of each missing `APPSTORE` app, waiting for you to press Get
5. reboots
6. starts the redirect, unless the device has no button or home rules
7. sets up the screensaver and copies your media

It leaves `/data/local/tmp/firetv-reclaim.setup` on the device, which tells the Docker watchdog the device is done. Re-running setup is safe, e.g. after a factory reset or a Fire OS update that undoes things.

### With the script (one-off, from a computer)

Needs Linux with `curl`, `unzip` and `python3`. An `adb` on the PATH is used; without one, Google's platform-tools are downloaded into `tools/`.

```sh
./setup.sh 192.168.1.50
```

Backups go to `backup/<ip>/` and a log of what changed to `logs/<ip>.log`.

The helper stops when the device reboots or loses power. These TVs also reboot by themselves now and then: after a set number of sleeps, the firmware powers the TV off for real instead of suspending it, and the next power-on is a fresh boot. Run `homeredirect/homeredirect.sh <ip> start` to start it again, or use the Docker watchdog, which does it within about 10 seconds of the TV coming back. Nothing on the TV itself can start it: the helper needs ADB, and Fire OS refuses ADB connections that come from the device.

### With Docker (homelab)

One container looks after any number of devices in `DEVICES`, each in its own loop, so a long job on one (a setup, a big media copy) doesn't delay the others. Every 10 seconds (`FAST`) it checks that each device is up and running the helper, and starts the helper again after a reboot or power cut. Every minute (`INTERVAL`), right after a reboot, and when settings change, it also:

- runs the full setup if the device hasn't been set up (set `SETUP: "0"` to turn this off)
- installs and uninstalls apps when `APPS` or `REMOVE` change; removed apps are saved and come back if you take them out of `REMOVE`
- installs newer releases of the apps when you press Update apps on the phone page
- sets the screensaver timing when `SCREENSAVER_START_MIN` or `SCREENSAVER_RUN_SEC` change, and imports Aerial Views' settings again when `SCREENSAVER_SOURCES` or `SCREENSAVER_QUALITY` change (with Aerial Views in `APPS`)
- pushes changed rules, which the helper picks up live, and new helper builds; stops the helper on a device whose rules are taken away (e.g. switched to the `minimal` preset)
- copies your media when the `media/` folder changes

With `REMOTE_PORT` set, it also serves a phone remote page (see Phone remote). With `NOTIFY_URL` set, it posts a line to that address when a device needs you: setup failed, the helper refused to run, or the device is waiting for "Allow USB debugging". An [ntfy](https://ntfy.sh) topic or a Home Assistant webhook works. `GITHUB_TOKEN` raises GitHub's API rate limit for app downloads, which is 60 requests an hour without one.

The image is built by GitHub Actions and published to `ghcr.io/nirbhayagga/firetv-reclaim`, for amd64 and arm64. It compiles the helper from source. Copy `watchdog/docker-compose.yml` to the homelab, set `DEVICES`, then:

```sh
docker compose up -d
docker compose logs -f   # setup output, "rebooted", "started helper", "pushed ...", app and media changes, per device
```

On an SELinux host such as Fedora or RHEL, add `:Z` to each volume in the compose file, e.g. `./data:/data:Z`, or the container can't read its mounts.

Folders next to the compose file:

| Folder | Holds |
|---|---|
| `adb/` | the container's ADB key; keep it, or every device asks to allow a new one |
| `config/` | optional `firetv.conf`, `firetv-<ip>.conf`, `rules.conf`, `rules-<ip>.conf`, `presets/`; without them the image defaults are used. The phone page's Settings write `firetv-<ip>.conf` |
| `media/` | your screensaver videos and photos (see Screensaver) |
| `data/` | backups and logs from setup, downloaded apps |

- **One ADB client at a time:** Fire OS accepts only one ADB client per device. The watchdog disconnects after each check, and the scripts disconnect when they finish. If a desktop session is connected, the watchdog skips that device until it disconnects.
- **Unsupported devices:** if the helper refuses to run on a device, e.g. an unported Fire OS version, the watchdog logs why and retries hourly instead of every minute. A failed setup or app install is also retried hourly, or as soon as you save settings.
- **Building from source:** with a clone of the repo, switch the compose file to its `build:` line, or run `docker build -f watchdog/Dockerfile .` from the repo root.

### Phone remote

Typing a password or a search with the TV remote is slow. With `REMOTE_PORT` set (the compose file uses `8080`), open `http://<homelab>:8080` on a phone, pick the device, select a text box on the TV, and type on the phone. You don't need Amazon's Fire TV app. The page also has Delete, Clear field, Enter, a D-pad, Back, Home, Play/Pause, volume, Mute, Sleep and Wake, and a grid of the device's apps and HDMI inputs to open.

<img src="docs/phone-remote.png" alt="The phone page: a text box, the remote's buttons, volume and sleep keys, and the TV's apps" width="320">

- **Pairing:** press Pair, and the TV shows a 4-digit PIN to type on the page. The page then uses Amazon's own remote API, the one the Fire TV app uses, which runs on the TV and talks to the container directly on your network. Once paired:
  - any text works, accented letters and emoji included
  - "type live" sends the text box to the TV as you type
  - the app grid shows app icons
  - the pairing is saved in `data/remote/<ip>.token`; Unpair removes it
- **Amazon's quick menu:** the Inputs, Picture, Sound, Guide, Apps and Profile buttons open the entries of the TV's quick menu (the one a held Home opens) and leave it open, so the page's arrows and OK move through it. The sleep timer there is Amazon's own: pick a length (5 minutes to 3 hours, the lengths the TV offers) or off, and the page shows how long is left, read from the TV's alarm list over ADB. These need the page paired, because that overlay only takes the remote API's keys; `Sleep` sends the TV to sleep right away instead.
- **Without pairing**, and for anything the API can't do, the page uses the container's ADB connection, which it shares with the watchdog, so it doesn't take the single ADB slot. Text is then limited to what's on a US keyboard, and the page says how many characters it skipped.
- **PIN screen:** pairing needs Amazon's PIN screen app (`com.amazon.storm.lightning.tutorial`). The debloat leaves it alone and turns it back on if something else disabled it.
- **Stuck API:** Amazon's API server sometimes stops answering until it's restarted. The page restarts it over ADB and tries again, which takes about 10 seconds.
- **Settings:** the Settings section shows whether the helper is running (or that the TV is waiting for you to allow USB debugging, or that another computer has its ADB connection) and when the TV last booted, and changes what the Home button and the app, Alexa and Live TV buttons open, which catalog apps are installed or removed, and when the screensaver starts and the TV sleeps. Saving writes the device's `firetv-<ip>.conf`, and the watchdog applies it within seconds, or when the TV is next on. Apply again does everything over: apps, screensaver settings, media, rules. Update apps installs newer releases of the apps that came from GitHub, Kodi or VideoLAN.
- **Enter:** when Amazon's on-screen keyboard is showing, Enter goes to its Next/Go key; otherwise it sends a normal Enter.
- **As an app:** the page can be installed on a phone's home screen and opens without the browser bars. Chrome on Android installs it only from an HTTPS address, e.g. through your reverse proxy with a certificate; from plain `http://`, Add to Home screen makes a shortcut that opens a normal browser tab. On an iPhone, use Share > Add to Home Screen.
- **What it can do:** type, press the keys listed above and open apps, the same as someone holding the remote, and change the settings above. It can't run commands on the TVs; text is quoted, keys come from a fixed list, and app names and settings are checked against the catalog.
- **Access:** set `REMOTE_PASSWORD`; the browser asks for it once, with any user name. Without one, anyone who can reach the port can use the page, so keep it on your LAN or behind your reverse proxy's login. The password goes over plain HTTP, so it guards against people on your network, not against someone watching the traffic. Remove `REMOTE_PORT` to turn the page off.
- **Other websites:** the page only takes JSON from its own address, so a website someone opens on your network can't send keys through it.

The page's requests work from scripts too, e.g. Home Assistant's `rest_command`. `device` is an entry of `DEVICES` with its port; keys are `up`, `down`, `left`, `right`, `ok`, `back`, `home`, `playpause`, `enter`, `backspace`, `clear`, `volup`, `voldown`, `mute`, `sleep` and `wake`; `id` is a package or `<package>/<activity>`. `/quickmenu` takes `item` (`profile`, `channel_guide`, `inputs`, `apps`, `sleep_timer`, `picture`, `sound`) and `/sleeptimer` takes `minutes` (0 for off, or 5, 10, 15, 30, 60, 90, 120, 150, 180); `/status` answers with `sleep_in` seconds. `/launch` also takes `url` (a link or deep link, opened in the app that handles it, or in `id`'s package), and `/restart-remote` restarts the TV's remote API (Amazon's `turnstile` service) when it stops answering. While someone watches a device, its status also carries what's playing: `title`, `artist`, `album` and `position` (seconds), read from the app's media session.

```yaml
rest_command:
  firetv_key:
    url: http://homelab:8080/key
    method: post
    content_type: application/json
    username: ha
    password: !secret firetv_remote_password
    payload: '{"device": "{{ device }}", "key": "{{ key }}"}'
  firetv_launch:
    url: http://homelab:8080/launch
    method: post
    content_type: application/json
    username: ha
    password: !secret firetv_remote_password
    payload: '{"device": "{{ device }}", "id": "{{ app }}"}'
  firetv_text:
    url: http://homelab:8080/text
    method: post
    content_type: application/json
    username: ha
    password: !secret firetv_remote_password
    payload: '{"device": "{{ device }}", "text": {{ text | to_json }}, "enter": true}'
```

Then, e.g., `rest_command.firetv_launch` with `device: "192.168.1.50:5555"` and `app: org.jellyfin.androidtv`.

Settings have requests of their own:

- `/settings` returns a device's settings, its status and the choices (`"choices": false` skips reading the TV's apps). The status says whether the TV is reachable (`reachable`), whether ADB can be used (`adb`: `ok`, `unauthorized` while the TV waits for "Allow USB debugging", `busy` while another computer holds the connection), whether the helper runs (`helper`) or isn't wanted at all (`helper_wanted` is false when the device has no rules), and when it booted. For two minutes after each request, the watchdog also reads whether the screen is on (or showing the screensaver), the app in front and whether it's playing, so whoever is asking gets those too.
- `/settings/save` takes any of `home_app`, `buttons`, `apps`, `remove`, `screensaver_start_min` and `screensaver_run_sec`.
- `/settings/apply` applies everything again; `/settings/update` installs newer app releases.

The [ha-firetv-local](https://github.com/nirbhayagga/ha-firetv-local) integration for Home Assistant uses them: give it the watchdog's address in its options, and the settings show up as selects, switches and a button next to the TV's media player.

## Screensaver

[Aerial Views](https://github.com/theothernt/AerialViews) replaces Amazon's screensaver. It streams over 250 aerial videos from Apple, Amazon, Jetson Creative and Robin Fourcade. This repo ships no videos.

- **Quality:** a probe in the helper dex reads each device's largest display mode, HDR types and hardware HEVC support, and picks the best quality that will display correctly. Apple's HDR versions are Dolby Vision, so a screen with only HDR10 gets 4K HEVC SDR. A 1080p screen gets 1080p, and a device without HEVC gets H.264.
- **Data:** a 4K video streams at about 1.7 MB/s. By default the screensaver starts after 5 minutes idle, plays for 60 seconds (about 100 MB), then the device sleeps. Change this with `SCREENSAVER_START_MIN` and `SCREENSAVER_RUN_SEC`.
- **Settings:** setup writes Aerial Views' settings as a file, opens it in the app and presses Import. Import merges with the app's other settings rather than replacing them. If the press fails, setup asks you to press Import on the screen.

Your own videos and photos:

- Files in `media/all/` go to every device, and files in `media/<ip>/` go to one device. Subfolders are fine.
- The device copy mirrors the folder: an empty folder clears it, but a missing folder leaves the device as it is.
- They're copied to the device's `Screensaver` folder, which Aerial Views plays alongside the streamed sets. Set `SCREENSAVER_SOURCES="local"` to play only your own media, with no streaming at all.
- The folder is mirrored, so deleting a file from `media/` deletes it from the device.
- A file that would leave less than `MEDIA_RESERVE_MB` free is skipped, and the summary line says how many were skipped and how much space is free.
- From a computer, run `./screensaver.sh <ip> media`. The Docker watchdog copies changes on its own.

For a library too big for the device, add a Samba, WebDAV or Immich source in Aerial Views' settings instead; it streams from there.

## Remote buttons and rules

`HOME_APP` and `BUTTONS` in `firetv.conf` set what the Home and app buttons open. The defaults are for the Toshiba remote:

| Button | Key | Opens |
|---|---|---|
| Home | | Projectivy |
| Netflix | `APP_1` | Disney+ |
| Prime Video | `APP_2` | Jellyfin |
| HBO | `APP_3` | YouTube |
| PS Vue | `APP_4` | Wholphin |
| Alexa | `SEARCH` | stock |
| Live TV | `LIVE_TV` | stock (Amazon's guide) |

A target is an app name from `apps.conf`, a package, `<package>/<activity>`, or a key, e.g. `key:TV_INPUT_HDMI_1`. Projectivy also has an Inputs row for the HDMI ports. A button whose app isn't installed opens that app's Appstore page instead, so the defaults above work on a signed-in device once you press Get for Disney+ and YouTube, or install Jellyfin by adding it to `APPS`.

Any button the debug log names can be mapped, not just the app buttons. For example, `SEARCH=key:TV_INPUT_HDMI_1 LIVE_TV=key:TV_INPUT_HDMI_2` turns the Alexa and Live TV buttons into input buttons. A button that opens an app screen, such as Live TV's guide, has that screen replaced before it shows. The Alexa button only shows an overlay, so its target opens when you let go of it, and the overlay may flash first.

Other remotes have other buttons. To find their key names:

1. Run `homeredirect/homeredirect.sh <ip> debug`.
2. Press each button.
3. Read the button names with `homeredirect/homeredirect.sh <ip> log`.
4. Run `homeredirect/homeredirect.sh <ip> restart` to leave debug mode.

Then set `BUTTONS` for that device in `firetv-<ip>.conf`.

Extra rules, such as sending every Prime Video launch to Disney+, go in `homeredirect/rules.conf` or a device's `rules-<ip>.conf` (in `config/` with Docker). They're checked before `HOME_APP` and `BUTTONS`, and the format is documented in `rules.conf`. `homeredirect/homeredirect.sh <ip> rules` prints what a device gets.

Controlling the helper on one device:

```sh
homeredirect/homeredirect.sh <ip> status|log|debug|deploy|start|restart|stop|pause|resume|rules
```

- `deploy` pushes the dex and rules, then restarts the helper.
- `pause` and `resume` turn every rule off and on without stopping the helper.

## How the redirect works

Fire OS 6.7 blocks every normal way to replace the home screen:

- the Amazon launcher is a protected package
- the Home button ignores the default-launcher setting
- third-party accessibility services never get started

`HomeRedirect` is a small Java program that runs as the ADB shell user through `app_process`. It registers as Android's activity controller, the hook test tools use to approve each activity start. It cancels Amazon's home screen and starts your launcher instead, so Amazon's home never appears on screen. For the app buttons, it follows the system log to see which button was just pressed.

Safety:

- It refuses to start unless the hidden framework interface matches stock Android 7.1.
- If it dies, Android drops it on the next activity start and the device behaves as stock.
- It can be paused with `/data/local/tmp/homeredirect.off` on the device.

## Undo

```sh
./firetv-debloat.sh <ip> restore          # re-enables everything, reinstalls saved APKs, resets animations
./screensaver.sh <ip> restore             # the screensaver and timing from the backup (Amazon's defaults without one)
homeredirect/homeredirect.sh <ip> stop    # also stop the watchdog if it runs
```

- Uninstalled apps come back from the APKs saved in `backup/<ip>/apks/`. Apps uninstalled before this backup existed come back from the Appstore.
- Privacy toggles are under Settings > Preferences > Privacy Settings.
- The original settings of each device are in `backup/<ip>/`.

## Blocking at the DNS level

If your network has a DNS blocker (AdGuard Home, Pi-hole), the lists in `dns/` cover what the debloat can't reach, such as the protected packages and apps that report on their own:

- `dns/telemetry.txt`: metrics, logging, crash reports and ads. The lists these come from block them without breaking the home screen, Appstore, sign-in or streaming.
- `dns/updates.txt`: Fire OS system updates. Optional, since it also blocks security fixes. Appstore app updates aren't affected.

Add them to the blocker as lists of your own (AdGuard Home: Filters > DNS blocklists > Add a custom list). They're in adblock syntax, so each line also covers subdomains.

## Known limits

- The Alexa core (`com.amazon.vizzini`) is a persistent system app, so Fire OS re-enables it at every boot.
- The main update service is protected. It's blocked from running in the background, but an update could still arrive. If one undoes anything, run setup again.
- Amazon's launcher still runs in the background; it just never shows.
- If Fire OS switches the screensaver back to Amazon's, e.g. after you change it in Settings, run `./screensaver.sh <ip> apply`, or press Apply again on the phone page.
- The backup covers settings, package states and the APKs of removed apps, which is everything setup changes. App data and logins can't be backed up without root.

## Files

| File | What it does |
|---|---|
| `firetv.conf` | settings |
| `presets/` | ready-made settings for kinds of devices |
| `apps.conf` | app catalog: names, packages, sources |
| `setup.sh` | full setup for one device |
| `firetv-debloat.sh` | package lists and settings (`apply` / `restore`) |
| `screensaver.sh` | Aerial Views settings, timing and media copy (`apply` / `timing` / `media` / `restore`) |
| `fetch_apks.py` | app download with checksum check |
| `apps.sh` | installs and uninstalls apps to match `APPS` and `REMOVE` |
| `lib.sh` | shared by the scripts: device address, adb, settings |
| `homeredirect/` | helper and display probe source, build script, extra rules, control script |
| `watchdog/` | homelab container (Dockerfile, compose file, loop script, phone remote) |
| `dns/` | domain block lists for a DNS blocker |
| `.github/` | CI (script checks, dex matches its source), image build and release workflows, Dependabot config |

## Releasing

Tag a commit `v<version>` after adding that version's section to `CHANGELOG.md`: the release workflow publishes a GitHub release with those notes, and the image workflow pushes `ghcr.io/nirbhayagga/firetv-reclaim:<version>`. A package first pushed from a private repo stays private on ghcr.io; make it public in the package's settings after the first push, or `docker compose pull` fails with "denied".

## License

MIT, see [LICENSE](LICENSE). Changes are listed in [CHANGELOG.md](CHANGELOG.md).
