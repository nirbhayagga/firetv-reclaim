# firetv-reclaim

Take back an Amazon Fire TV device (a Fire TV Edition TV or a Fire TV Stick) over ADB, without root:

- debloat Fire OS
- swap Amazon's home screen for Projectivy, with no flash of the Amazon screen
- remap the remote's app buttons to the apps you actually use

What `setup.sh` does to a device:

- **Privacy:** limits ad tracking and turns off interest-based ads and usage-data collection.
- **Debloat:** disables about 40 Amazon packages: telemetry, ads/sponsored content, shopping, most of Alexa, Prime Video, Freevee, Music, Photos, Silk, Games, Kids, Channels, tutorials, forced-update prompts. Packages Fire OS marks as protected are blocked from running in the background instead.
- **Cleanup:** uninstalls Netflix, HBO Max, Starz and Apple TV, and turns animations off.
- **Apps:** installs Projectivy Launcher, Wholphin (Jellyfin) and TV Bro (browser) from their GitHub releases, after checking GitHub's SHA-256 checksums.
- **Redirect:** starts HomeRedirect, which opens Projectivy instead of Amazon's home and remaps the remote's app buttons (see below).

Nothing is deleted from the system partition. Everything can be undone (see Undo).

## Tested devices

| Device | Fire OS | Debloat | HomeRedirect | Buttons |
|---|---|---|---|---|
| Toshiba 43LF621U19 Fire TV Edition (AFTKMST12) | 6.7.1.1 (Android 7.1) | yes | yes | yes |
| Fire TV Stick | — | not tested yet | | |

Notes on other devices:

- **Fire OS 6 devices**, such as the Fire TV Stick 4K (2018), should work as-is.
- **Fire OS 7 and 8** (Android 9 and 11): the debloat works, since missing packages are skipped. HomeRedirect checks the framework on startup and refuses to run until it's ported. Projectivy's own accessibility override may already work there.
- **Vega OS** (Fire TV Stick 4K Select, 2025) isn't Android, so none of this applies.

## Requirements

- Linux with `curl`, `unzip` and `python3`. `adb` is downloaded into `tools/` automatically.
- On the device, turn on Settings > My Fire TV > Developer options > ADB debugging. The device and the computer must be on the same network.
- To rebuild the helper you also need a JDK (`homeredirect/build.sh`). A prebuilt `homeredirect/homeredirect.dex` is included for `setup.sh`, and the Docker image builds its own copy from source.

## Set up a device

```sh
./setup.sh 192.168.1.50
```

When "Allow USB debugging?" appears on screen, tick "Always allow" and press OK. The script then:

1. backs up the package list and settings to `backup/<ip>/`
2. runs the debloat and installs the apps
3. reboots
4. starts the redirect

Afterwards, on the device:

- Open Projectivy once to finish its setup. Allow TV listings; notification access is optional.
- Go to Settings > Preferences > Featured Content and turn off video and audio autoplay.

## Keep the redirect running (homelab)

The helper survives the device being switched off and on, but not a reboot or power cut. One watchdog container looks after any number of devices. Every minute it checks each device in `DEVICES`, and for each one it:

- restarts the helper if it isn't running
- pushes changed rules, which the helper picks up live
- pushes a new helper build, then restarts it

The image is built by GitHub Actions and published to `ghcr.io/nirbhayagga/firetv-reclaim`, for amd64 and arm64. It compiles the helper from source, so no repo clone or JDK is needed on the homelab. Copy `watchdog/docker-compose.yml` there, set `DEVICES`, then:

```sh
docker compose up -d
docker compose logs -f   # "started helper" / "pushed ..." per device
```

- **First connection:** each device asks to allow the container's ADB key; tick "Always allow". The `adb/` folder holds that key, so keep it.
- **Rules:** put custom rules in `rules/` (`rules.conf`, or `rules-<ip>.conf` for one device). Without them, the defaults baked into the image are used.
- **Building from source:** with a clone of the repo, switch the compose file to its `build:` line, or run `docker build -f watchdog/Dockerfile .` from the repo root.
- **One ADB client at a time:** Fire OS accepts only one ADB client per device. The watchdog disconnects after each check, and `setup.sh` and `homeredirect.sh` disconnect when they finish. If a desktop session is connected, the watchdog skips that device for a cycle.
- **Unsupported devices:** if the helper refuses to run on a device, e.g. an unported Fire OS version, the watchdog logs why and retries hourly instead of every minute.

## Remote buttons and rules

Rules live in `homeredirect/rules.conf`. For a device that needs different rules, create `homeredirect/rules-<ip>.conf`. The format is documented at the top of the file. The defaults are for the Toshiba remote:

| Button | Key | Opens |
|---|---|---|
| Home | | Projectivy |
| Netflix | `APP_1` | Disney+ |
| Prime Video | `APP_2` | Jellyfin |
| HBO | `APP_3` | YouTube |
| PS Vue | `APP_4` | Wholphin |

A target can also be a key, e.g. `key:TV_INPUT_HDMI_1`. Projectivy also has an Inputs row for the HDMI ports.

To map a different remote:

1. Run `homeredirect/homeredirect.sh <ip> debug`.
2. Press each app button.
3. Read the button names with `homeredirect/homeredirect.sh <ip> log`.
4. Run `homeredirect/homeredirect.sh <ip> restart` to leave debug mode.

Controlling the helper on one device:

```sh
homeredirect/homeredirect.sh <ip> status|log|debug|deploy|restart|stop|pause|resume
```

- `deploy` pushes the dex and rules, then restarts the helper.
- `pause` and `resume` turn every rule off and on without stopping the helper.

## How the redirect works

Fire OS 6.7 blocks every normal way to replace the home screen:

- the Amazon launcher is a protected package
- the Home button ignores the default-launcher setting
- third-party accessibility services never get started

`HomeRedirect` is a 14 KB Java program that runs as the ADB shell user through `app_process`. It registers as Android's activity controller, the hook test tools use to approve each activity start. It cancels Amazon's home screen and starts Projectivy, so Amazon's home never appears on screen. For the app buttons, it follows the system log to see which button was just pressed.

Safety:

- It refuses to start unless the hidden framework interface matches stock Android 7.1.
- If it dies, Android drops it on the next activity start and the device behaves as stock.
- It can be paused with `/data/local/tmp/homeredirect.off` on the device.

## Undo

```sh
./firetv-debloat.sh restore <ip>          # re-enables everything and resets animations
homeredirect/homeredirect.sh <ip> stop    # also stop the watchdog if it runs
```

- Uninstalled apps come back from the Appstore.
- Privacy toggles are under Settings > Preferences > Privacy Settings.
- The original state of each device is in `backup/<ip>/`.

## Known limits

- The Alexa core (`com.amazon.vizzini`) is a persistent system app, so Fire OS re-enables it at every boot.
- The main update service is protected. It's blocked from running in the background, but an update could still arrive. If one undoes anything, re-run `./setup.sh <ip>`.
- Amazon's launcher still runs in the background; it just never shows.

## Files

| File | What it does |
|---|---|
| `setup.sh` | full setup for one device |
| `firetv-debloat.sh` | package lists and settings (`apply` / `restore`) |
| `fetch_apks.py` | app list and download with checksum check |
| `homeredirect/` | helper source, build script, rules, control script |
| `watchdog/` | homelab container (Dockerfile, compose file, loop script) |
| `.github/` | image build workflow and Dependabot config |
| `logs/<ip>.log` | per-device record of what was changed (git-ignored) |
