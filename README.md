# firetv-reclaim

Take back an Amazon Fire TV device (a Fire TV Edition TV or a Fire TV Stick) over ADB, without root:

- debloat Fire OS
- swap Amazon's home screen for Projectivy, with no flash of the Amazon screen
- remap the remote's app buttons to the apps you actually use
- replace Amazon's screensaver, which keeps asking you to personalize it or sign in

Set a device up once from a computer with `setup.sh`, or let a Docker container on a homelab set up new devices and keep them running.

What setup does to a device:

- **Backup:** saves the package list, `getprop` and every Fire OS setting before changing anything, and the APKs of any app it uninstalls.
- **Privacy:** limits ad tracking and turns off interest-based ads and usage-data collection.
- **Debloat:** disables about 40 Amazon packages: telemetry, ads/sponsored content, shopping, most of Alexa, Prime Video, Freevee, Music, Photos, Silk, Games, Kids, Channels, tutorials, forced-update prompts. Packages Fire OS marks as protected are blocked from running in the background instead.
- **Cleanup:** turns animations and featured-content autoplay off, and uninstalls the preinstalled apps you list in `REMOVE` (none by default).
- **Apps:** installs the apps you list from their releases, after checking SHA-256 checksums: Projectivy Launcher, Wholphin (Jellyfin), TV Bro (browser) and Aerial Views (screensaver) by default. Apps that only exist on the Amazon Appstore get their Appstore page opened instead.
- **Redirect:** starts HomeRedirect, which opens your launcher instead of Amazon's home and remaps the remote's app buttons.
- **Screensaver:** makes Aerial Views the screensaver, at the best quality the screen supports, and copies your own videos and photos to the device.

Nothing is deleted from the system partition. Everything can be undone (see Undo).

## Tested devices

| Device | Fire OS | Debloat | HomeRedirect | Buttons | Screensaver |
|---|---|---|---|---|---|
| Toshiba 43LF621U19 Fire TV Edition (AFTKMST12) | 6.7.1.1 (Android 7.1) | yes | yes | yes | yes, 4K |
| Fire TV Stick 4K Max (AFTKRT) | 8.1.8.5 (Android 11) | not set up yet | needs porting | | |

Notes on other devices:

- **Fire OS 6 devices**, such as the Fire TV Stick 4K (2018), should work as-is.
- **Fire OS 7 and 8** (Android 9 and 11): the debloat works, since missing packages are skipped. HomeRedirect checks the framework on startup and refuses to run until it's ported. Projectivy's own accessibility override may already work there. The screensaver also sets the extra settings Aerial Views needs on Fire OS 7.6 and 8.1.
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

- **From GitHub releases**, checked against GitHub's SHA-256: `projectivy`, `wholphin`, `jellyfin`, `smarttube`, `tvbro`, `aerialviews`, `moonlight`, `nova`
- **From Kodi's mirror**, checked against its `.sha256` file: `kodi`
- **Appstore only:** `youtube`, `netflix`, `disneyplus`, `max`, `appletv`, `starz`, `peacock`
- **Built in:** `primevideo`

Amazon has no download API and Appstore APKs can't be redistributed, so for apps in `APPSTORE` setup opens the app's Appstore page and waits for you to press Get. That needs an Amazon account on the device.

To add an app, add a line to `apps.conf` with its name, package and source.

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

Needs Linux with `curl`, `unzip` and `python3`. `adb` is downloaded into `tools/` automatically.

```sh
./setup.sh 192.168.1.50
```

Backups go to `backup/<ip>/` and a log of what changed to `logs/<ip>.log`.

The helper stops when the device reboots or loses power. Run `homeredirect/homeredirect.sh <ip> start` to start it again, or use the Docker watchdog.

### With Docker (homelab)

One container looks after any number of devices. Every minute it checks each device in `DEVICES`:

- If the device hasn't been set up, it runs the full setup. Set `SETUP: "0"` to turn this off.
- It starts the helper again after a reboot or power cut.
- It pushes changed rules, which the helper picks up live, and new helper builds.
- It copies your media when the `media/` folder changes.
- With `REMOTE_PORT` set, it serves a phone keyboard page (see Phone keyboard).

The image is built by GitHub Actions and published to `ghcr.io/nirbhayagga/firetv-reclaim`, for amd64 and arm64. It compiles the helper from source. Copy `watchdog/docker-compose.yml` to the homelab, set `DEVICES`, then:

```sh
docker compose up -d
docker compose logs -f   # setup output, "started helper", "pushed ...", media copies, per device
```

Folders next to the compose file:

| Folder | Holds |
|---|---|
| `adb/` | the container's ADB key; keep it, or every device asks to allow a new one |
| `config/` | optional `firetv.conf`, `firetv-<ip>.conf`, `rules.conf`, `rules-<ip>.conf`, `presets/`; without them the image defaults are used |
| `media/` | your screensaver videos and photos (see Screensaver) |
| `data/` | backups and logs from setup, downloaded apps |

- **One ADB client at a time:** Fire OS accepts only one ADB client per device. The watchdog disconnects after each check, and the scripts disconnect when they finish. If a desktop session is connected, the watchdog skips that device for a cycle.
- **Unsupported devices:** if the helper refuses to run on a device, e.g. an unported Fire OS version, the watchdog logs why and retries hourly instead of every minute. A failed setup is also retried hourly.
- **Building from source:** with a clone of the repo, switch the compose file to its `build:` line, or run `docker build -f watchdog/Dockerfile .` from the repo root.

### Phone keyboard

Typing a password or a search with the TV remote is slow. With `REMOTE_PORT` set (the compose file uses `8080`), open `http://<homelab>:8080` on a phone, pick the device, select a text box on the TV, and type on the phone. You don't need Amazon's Fire TV app or an Amazon account. The page also has Delete, Clear field, Enter, a D-pad, Back, Home and Play/Pause.

- It sends keys over the container's own ADB connection, so it doesn't take the single ADB slot from the watchdog.
- **Enter:** when Amazon's on-screen keyboard is showing, Enter goes to its Next/Go key, which is Play/Pause on that keyboard; otherwise it sends a normal Enter.
- **Characters:** only what's on a US keyboard. Accented letters and emoji are skipped, and the page says how many.
- **What it can do:** type text and press the keys listed above, the same as someone holding the remote. It can't run commands on the TVs; text is quoted, and keys come from a fixed list.
- **Access:** set `REMOTE_PASSWORD`; the browser asks for it once, with any user name. Without one, anyone who can reach the port can use the page, so keep it on your LAN or behind your reverse proxy's login. The password goes over plain HTTP, so it guards against people on your network, not against someone watching the traffic. Remove `REMOTE_PORT` to turn the page off.
- **Other websites:** the page only takes JSON from its own address, so a website someone opens on your network can't send keys through it.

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

A target is an app name from `apps.conf`, a package, `<package>/<activity>`, or a key, e.g. `key:TV_INPUT_HDMI_1`. Projectivy also has an Inputs row for the HDMI ports.

Other remotes have other buttons. To find their key names:

1. Run `homeredirect/homeredirect.sh <ip> debug`.
2. Press each app button.
3. Read the button names with `homeredirect/homeredirect.sh <ip> log`.
4. Run `homeredirect/homeredirect.sh <ip> restart` to leave debug mode.

Then set `BUTTONS` for that device in `firetv-<ip>.conf`.

Extra rules, such as sending every Prime Video launch to Disney+, go in `homeredirect/rules.conf` or a device's `rules-<ip>.conf` (in `config/` with Docker). They're checked before `HOME_APP` and `BUTTONS`, and the format is documented in `rules.conf`. `homeredirect/homeredirect.sh <ip> rules` prints what a device gets.

Controlling the helper on one device:

```sh
homeredirect/homeredirect.sh <ip> status|log|debug|deploy|restart|stop|pause|resume|rules
```

- `deploy` pushes the dex and rules, then restarts the helper.
- `pause` and `resume` turn every rule off and on without stopping the helper.

## How the redirect works

Fire OS 6.7 blocks every normal way to replace the home screen:

- the Amazon launcher is a protected package
- the Home button ignores the default-launcher setting
- third-party accessibility services never get started

`HomeRedirect` is a small Java program that runs as the ADB shell user through `app_process`. It registers as Android's activity controller, the hook test tools use to approve each activity start. It cancels Amazon's home screen and starts Projectivy, so Amazon's home never appears on screen. For the app buttons, it follows the system log to see which button was just pressed.

Safety:

- It refuses to start unless the hidden framework interface matches stock Android 7.1.
- If it dies, Android drops it on the next activity start and the device behaves as stock.
- It can be paused with `/data/local/tmp/homeredirect.off` on the device.

## Undo

```sh
./firetv-debloat.sh restore <ip>          # re-enables everything, reinstalls saved APKs, resets animations
./screensaver.sh <ip> restore             # Amazon's screensaver and Fire OS timing
homeredirect/homeredirect.sh <ip> stop    # also stop the watchdog if it runs
```

- Uninstalled apps come back from the APKs saved in `backup/<ip>/apks/`. Apps uninstalled before this backup existed come back from the Appstore.
- Privacy toggles are under Settings > Preferences > Privacy Settings.
- The original settings of each device are in `backup/<ip>/`.

## Known limits

- The Alexa core (`com.amazon.vizzini`) is a persistent system app, so Fire OS re-enables it at every boot.
- The main update service is protected. It's blocked from running in the background, but an update could still arrive. If one undoes anything, run setup again.
- Amazon's launcher still runs in the background; it just never shows.
- If Fire OS switches the screensaver back to Amazon's, e.g. after you change it in Settings, run `./screensaver.sh <ip> apply`.
- The backup covers settings, package states and the APKs of removed apps, which is everything setup changes. App data and logins can't be backed up without root.

## Files

| File | What it does |
|---|---|
| `firetv.conf` | settings |
| `presets/` | ready-made settings for kinds of devices |
| `apps.conf` | app catalog: names, packages, sources |
| `setup.sh` | full setup for one device |
| `firetv-debloat.sh` | package lists and settings (`apply` / `restore`) |
| `screensaver.sh` | Aerial Views settings and media copy (`apply` / `media` / `restore`) |
| `fetch_apks.py` | app download with checksum check |
| `lib.sh` | shared by the scripts: device address, adb, settings |
| `homeredirect/` | helper and display probe source, build script, extra rules, control script |
| `watchdog/` | homelab container (Dockerfile, compose file, loop script, phone keyboard) |
| `.github/` | image build workflow and Dependabot config |
