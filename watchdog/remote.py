"""Phone remote for the Fire TVs: type into the focused text box, press keys and open apps.

Once the page is paired with a device it uses Amazon's own remote API (the one the Fire TV app uses):
any text including emoji, app names and icons, and no ADB connection. Before pairing, and for what the
API can't do, it uses ADB through the container's ADB server, which it shares with the watchdog.
Started by watchdog.sh when REMOTE_PORT is set. Its Settings section (and Home Assistant, through the
same requests) edits each device's firetv-<ip>.conf, which the watchdog then applies.
"""
import base64
import contextlib
import fcntl
import hmac
import http.client
import json
import os
import re
import shlex
import socket
import ssl
import subprocess
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, urlsplit

ADB = os.environ.get("ADB", "adb")
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # repo root, /app in the image
TOKENS = os.path.join(os.environ.get("DATA", ROOT), "remote")  # pairing tokens, one <ip>.token per device
PORT = int(os.environ.get("REMOTE_PORT", "8080"))
DEVICES = [d if ":" in d else d + ":5555" for d in os.environ.get("DEVICES", "").split()]
PASSWORD = os.environ.get("REMOTE_PASSWORD", "")  # asked by the browser once, with any user name
CONFIG_DIR = os.environ.get("CONFIG_DIR", ROOT)  # firetv-<ip>.conf, which Settings writes
STATE = os.environ.get("STATE", "/tmp/firetv-watchdog")  # shared with watchdog.sh
FAST = int(os.environ.get("FAST", "10"))
MAX_TEXT = 1000
ICONS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "icons")

# Lets phones install the page as an app. Paths are relative, so they work behind a proxy too.
MANIFEST = {
    "name": "Fire TV remote",
    "short_name": "TV remote",
    "start_url": ".",
    "scope": ".",
    "display": "standalone",
    "background_color": "#2f6fdb",
    "theme_color": "#2f6fdb",
    "icons": [
        {"src": "icon-192.png", "sizes": "192x192", "type": "image/png"},
        {"src": "icon-512.png", "sizes": "512x512", "type": "image/png"},
        {"src": "maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"},
    ],
}
ICON_FILES = {"/icon-192.png", "/icon-512.png", "/maskable-512.png", "/apple-touch-icon.png"}


class Failed(Exception):
    """A message for the page."""


# --- Amazon's remote API ("Lightning"): HTTPS on 8080, started by a request to 8009 ---

API_KEY = "0987654321"  # the same for every Fire TV
TLS = ssl._create_unverified_context()  # the devices use self-signed certificates
API_SERVER = "com.amazon.tv.turnstile"  # serves the API; once stuck, it answers nothing until restarted
API_KEYS = {"up": "dpad_up", "down": "dpad_down", "left": "dpad_left", "right": "dpad_right",
            "ok": "select", "back": "back", "home": "home"}


class Api:
    def __init__(self, device):
        self.device = device
        self.ip = device.split(":")[0]
        self.token_file = os.path.join(TOKENS, self.ip + ".token")

    @property
    def token(self):
        try:
            with open(self.token_file) as f:
                return f.read().strip()
        except OSError:
            return ""

    def call(self, method, path, body=None, auth=True):
        """Returns the parsed reply; starts the API first if it isn't listening."""
        for attempt in (1, 2):
            try:
                return self._call(method, path, body, auth)
            except ConnectionRefusedError:
                if attempt == 2:
                    raise Failed("the TV's remote API isn't answering")
                self.wake()
            except TimeoutError:
                # Connected, but no reply: the server is stuck (seen after a 405 to a POST with a body).
                if attempt == 2:
                    raise Failed("the TV's remote API stopped answering")
                shell(self.device, "am force-stop " + API_SERVER)
                self.wake()
            except OSError as e:
                raise Failed("can't reach the TV (off or asleep?): %s" % e)

    def _call(self, method, path, body, auth):
        headers = {"X-Api-Key": API_KEY, "Content-Type": "application/json; charset=utf-8"}
        if auth:
            headers["X-Client-Token"] = self.token
        conn = http.client.HTTPSConnection(self.ip, 8080, timeout=8, context=TLS)
        try:
            try:
                conn.connect()
            except TimeoutError as e:
                raise Failed("can't reach the TV (off or asleep?): %s" % e)
            conn.request(method, path, json.dumps(body, ensure_ascii=False).encode() if body is not None
                         else b"", headers)
            res = conn.getresponse()
            raw = res.read()
        finally:
            conn.close()
        try:
            data = json.loads(raw) if raw else None
        except ValueError:
            data = raw.decode("utf-8", "replace")
        if auth and res.status in (401, 403):
            raise Failed("the TV no longer accepts this pairing; pair again")
        if not 200 <= res.status < 300:
            detail = data.get("description") if isinstance(data, dict) else data
            raise Failed("the TV refused it (%d): %s" % (res.status, str(detail)[:200]))
        return data

    def wake(self):
        req = urllib.request.Request("http://%s:8009/apps/FireTVRemote" % self.ip, data=b"", method="POST",
                                     headers={"Content-Type": "text/plain"})
        try:
            urllib.request.urlopen(req, timeout=5).close()
        except OSError as e:
            raise Failed("can't reach the TV (off or asleep?): %s" % e)
        deadline = time.time() + 15
        while time.time() < deadline:
            try:
                socket.create_connection((self.ip, 8080), timeout=1).close()
                return
            except OSError:
                time.sleep(0.5)
        raise Failed("the TV's remote API didn't start")

    def show_pin(self):
        self.call("POST", "/v1/FireTV/pin/display", {"friendlyName": "firetv-reclaim"}, auth=False)

    def verify(self, pin):
        for _ in range(3):
            token = (self.call("POST", "/v1/FireTV/pin/verify", {"pin": pin}, auth=False) or {}).get("description")
            if token != "OK":  # "OK" means the token isn't ready yet
                break
            time.sleep(1)
        if not token or token == "OK":
            raise Failed("wrong PIN")
        os.makedirs(TOKENS, exist_ok=True)
        fd = os.open(self.token_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(token)

    def keyboard(self):
        """{"state": "hidden" | "visible" | "text", "text": ...}"""
        return self.call("GET", "/v1/FireTV/keyboard") or {}

    def set_text(self, text):  # replaces the field's text
        self.call("POST", "/v1/FireTV/keyboard", {"text": text})

    def key(self, name):
        action = "/v1/FireTV?action=" + API_KEYS[name]
        if name in ("home", "back"):
            self.call("POST", action)
        else:
            self.call("POST", action, {"keyActionType": "keyDown"})
            self.call("POST", action, {"keyActionType": "keyUp"})

    def hold(self, name, seconds):
        """Keeps a key down; a held Home opens Amazon's quick menu."""
        action = "/v1/FireTV?action=" + API_KEYS[name]
        self.call("POST", action, {"keyActionType": "keyDown"})
        try:
            time.sleep(seconds)
        finally:
            self.call("POST", action, {"keyActionType": "keyUp"})

    def play_pause(self):  # also Next/Go on Amazon's on-screen keyboard
        self.call("POST", "/v1/media?action=play")

    def apps(self, installed_only=True):
        """Amazon's list: Appstore apps only, and "isInstalled" can be out of date."""
        data = self.call("GET", "/v1/FireTV/appsV2") or []
        if isinstance(data, dict):
            data = next((v for v in data.values() if isinstance(v, list)), [])
        return sorted(({"name": a.get("name") or a["appId"], "id": a["appId"], "icon": a.get("tvIconArt") or ""}
                       for a in data if a.get("appId") and not a.get("isShortcutApp")
                       and (a.get("isInstalled") or not installed_only)),
                      key=lambda a: a["name"].lower())

    def launch(self, package):
        self.call("POST", "/v1/FireTV/app/" + quote(package, safe=""))


# --- ADB ---

KEYS = {"backspace": "KEYCODE_DEL", "back": "KEYCODE_BACK", "home": "KEYCODE_HOME",
        "up": "KEYCODE_DPAD_UP", "down": "KEYCODE_DPAD_DOWN", "left": "KEYCODE_DPAD_LEFT",
        "right": "KEYCODE_DPAD_RIGHT", "ok": "KEYCODE_DPAD_CENTER", "playpause": "KEYCODE_MEDIA_PLAY_PAUSE",
        "volup": "KEYCODE_VOLUME_UP", "voldown": "KEYCODE_VOLUME_DOWN", "mute": "KEYCODE_VOLUME_MUTE",
        "sleep": "KEYCODE_SLEEP", "wake": "KEYCODE_WAKEUP"}
CLEAR = "KEYCODE_MOVE_END" + " KEYCODE_DEL" * 80
# Display names for apps.conf names that don't capitalise into one.
PRETTY = {"aerialviews": "Aerial Views", "disneyplus": "Disney+", "tvbro": "TV Bro", "youtube": "YouTube",
          "smarttube": "SmartTube", "primevideo": "Prime Video", "appletv": "Apple TV", "vlc": "VLC",
          "justplayer": "Just Player", "smarttwitch": "SmartTwitchTV", "materialfiles": "Material Files",
          "immichframe": "ImmichFrame", "ltvlauncher": "LTV Launcher", "reclaim": "Reclaim Launcher",
          "localsend": "LocalSend", "keymapper": "Key Mapper", "airplay": "AirPlay receiver"}


def run_adb(args, timeout):
    try:
        return subprocess.run([ADB, *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Failed("the TV took too long to answer over ADB")


def adb(device, *args, timeout=30):
    return run_adb(["-s", device, *args], timeout)


@contextlib.contextmanager
def device_lock(device):
    """watchdog.sh's lock for the device: it disconnects ADB after its checks, never during ours."""
    os.makedirs(STATE, exist_ok=True)
    with open(os.path.join(STATE, device.split(":")[0] + ".lock"), "a") as f:
        deadline = time.time() + 20
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.time() > deadline:  # e.g. a long media copy; go ahead rather than fail
                    break
                time.sleep(0.2)
        yield


def shell(device, command):
    """Runs a device shell command, connecting first."""
    with device_lock(device):
        return _shell(device, command)


def _shell(device, command):
    if adb(device, "get-state", timeout=5).stdout.strip() != "device":
        out = run_adb(["connect", device], 10).stdout
        state = adb(device, "get-state", timeout=5)
        if state.stdout.strip() != "device":
            if "unauthorized" in out + state.stderr:
                raise Failed("allow USB debugging on the TV screen first")
            raise Failed("can't reach %s over ADB (off, asleep or another computer has ADB)" % device)
    res = adb(device, "shell", command)
    if res.returncode != 0 or "Exception" in res.stdout + res.stderr:
        raise Failed("the TV refused it: " + (res.stderr or res.stdout).strip()[-200:])
    return res.stdout


def adb_type(device, text):
    # `input text` only knows the characters on a US keyboard, and reads %s as a space.
    typable = "".join(c for c in text if " " <= c <= "~")
    if typable:
        shell(device, "input text " + shlex.quote(typable.replace(" ", "%s")))
    skipped = len(text) - len(typable)
    return "skipped %d character(s) ADB can't type; pair the page for those" % skipped if skipped else None


def adb_enter(device):
    # Amazon's on-screen keyboard reads Enter as "press the highlighted key"; its Next/Go is Play/Pause.
    ime = shell(device, "dumpsys input_method")
    amazon = "mInputShown=true" in ime and "mCurMethodId=com.amazon" in ime
    shell(device, "input keyevent " + ("KEYCODE_MEDIA_PLAY_PAUSE" if amazon else "KEYCODE_ENTER"))


def adb_apps(device):
    """Launchable apps; names come from apps.conf where known, there are no icons."""
    names = {}
    try:
        with open(os.path.join(ROOT, "apps.conf")) as f:
            for line in f:
                cols = line.split()
                if len(cols) >= 2 and not cols[0].startswith("#"):
                    names[cols[1].split("/")[0]] = cols[0]
    except OSError:
        pass
    found = []
    for category in ("LEANBACK_LAUNCHER", "LAUNCHER"):
        out = shell(device, "cmd package query-activities --brief -a android.intent.action.MAIN "
                            "-c android.intent.category." + category)
        found = re.findall(r"^\s+([\w.]+/[\w.$]+)\s*$", out, re.M)
        if found:
            break
    apps = []
    for comp in dict.fromkeys(found):
        pkg, activity = comp.split("/", 1)
        hdmi = re.search(r"HDMI(\d)", activity)
        name = "HDMI " + hdmi.group(1) if hdmi else names.get(pkg) or pkg.rsplit(".", 1)[-1]
        apps.append({"name": PRETTY.get(name) or name[:1].upper() + name[1:], "id": comp, "icon": ""})
    return sorted(apps, key=lambda a: a["name"].lower())


def adb_launch(device, app):
    if "/" in app:
        shell(device, "am start -n " + shlex.quote(app))
    else:
        shell(device, "monkey -p %s -c android.intent.category.LEANBACK_LAUNCHER 1" % shlex.quote(app))


# Amazon's catch-all, which takes every web link (to search for it).
LINK_CATCHALL = {"com.amazon.tv.intentsupport"}


def link_apps(device, url):
    """The packages with an activity that opens url, from the package manager."""
    out = shell(device, "cmd package query-activities --brief -a android.intent.action.VIEW "
                        "-c android.intent.category.BROWSABLE -d " + shlex.quote(url))
    return {line.strip().split("/")[0] for line in out.splitlines() if re.fullmatch(r"\s*[\w.]+/[\w.$]+\s*", line)}


def app_for_link(device, url):
    """The one app that claims a web link's site for itself, such as YouTube for youtube.com, or None.
    Browsers take every web link, so Android would ask which app to use ("Open with"), on the TV,
    where nobody may be watching; apps that also open an unrelated site are browsers, and don't count.
    None leaves it to Android: the app picked as the default, else the question."""
    scheme = re.match(r"(https?)://", url, re.I)
    if not scheme:
        return None  # a deep link's scheme (jellyfin://) already names its app
    try:
        apps = link_apps(device, url) - link_apps(device, scheme.group(1).lower() + "://example.invalid/")
    except Failed:
        return None
    apps -= LINK_CATCHALL
    return apps.pop() if len(apps) == 1 else None


def adb_launch_url(device, url, package=None):
    """Opens a link or a deep link (e.g. a YouTube video, a Jellyfin item) in the app that handles it."""
    package = package or app_for_link(device, url)
    command = "am start -a android.intent.action.VIEW -d " + shlex.quote(url)
    if package:
        command += " -p " + shlex.quote(package)
    shell(device, command)


# --- Settings: what the Home and remote buttons open, and which apps are installed or removed ---

BUTTON_NAMES = {"APP_1": "App button 1", "APP_2": "App button 2", "APP_3": "App button 3",
                "APP_4": "App button 4", "SEARCH": "Alexa button", "LIVE_TV": "Live TV button"}
BUTTON = re.compile(r"[A-Z][A-Z0-9_]{0,30}")
TARGET = re.compile(r"[A-Za-z0-9_.:/-]{1,200}")  # also safe inside the quotes of the sourced settings file
INSTALLABLE = ("github:", "kodi", "vlc")  # apps.conf sources the watchdog can install


def catalog():
    """apps.conf: {name: (package or package/activity, source, {option: value})}."""
    apps = {}
    with open(os.path.join(ROOT, "apps.conf")) as f:
        for line in f:
            cols = line.split("#", 1)[0].split()
            if len(cols) >= 3:
                options = dict(o.split("=", 1) for o in cols[3:] if "=" in o)
                apps[cols[0]] = (cols[1], cols[2], options)
    return apps


def pretty(name):
    hdmi = re.fullmatch(r"key:TV_INPUT_HDMI_(\d)", name)
    if hdmi:
        return "HDMI " + hdmi.group(1)
    if name.startswith("key:"):
        return name[4:].replace("_", " ").title() + " key"
    return PRETTY.get(name) or name[:1].upper() + name[1:]


def current_settings(device):
    """The settings as the scripts see them: firetv.conf, preset, firetv-<ip>.conf."""
    script = ('. "$0/lib.sh" "$1" >/dev/null && printf "%s\\n" "$HOME_APP" "$BUTTONS" "$APPS" "$REMOVE" '
              '"$SCREENSAVER_START_MIN" "$SCREENSAVER_RUN_SEC"')
    res = subprocess.run(["bash", "-c", script, ROOT, device], capture_output=True, text=True, timeout=10)
    if res.returncode != 0:
        raise Failed("can't read the settings: " + (res.stderr or res.stdout).strip()[-200:])
    home, buttons, apps, remove, start, run = (res.stdout.split("\n") + [""] * 6)[:6]
    return {"home_app": home, "buttons": dict(b.split("=", 1) for b in buttons.split() if "=" in b),
            "apps": apps.split(), "remove": remove.split(),
            "screensaver_start_min": int(start) if start.isdigit() else None,
            "screensaver_run_sec": int(run) if run.isdigit() else None}


# Android's PlaybackState: fast-forwarding, rewinding, buffering and connecting count as playing.
PLAYBACK = {"2": "paused", "3": "playing", "4": "playing", "5": "playing", "6": "playing", "8": "playing"}


def watchdog_status(ip):
    """What watchdog.sh last saw: reachable, helper running, boot and check times, and while someone
    is watching, the screen (on, screensaver, off), the app in front and whether it's playing."""
    try:
        with open(os.path.join(STATE, ip + ".status")) as f:
            fields = f.read().split()
        reachable, helper, booted, checked = fields[:4]
    except (OSError, ValueError):
        return None
    status = {"reachable": reachable == "1", "helper": {"1": True, "0": False}.get(helper),
              # n: no rules, so no helper is wanted (e.g. the minimal preset)
              "helper_wanted": helper != "n",
              # u: the TV is waiting for "Allow USB debugging"; -: another computer holds its ADB slot
              "adb": {"u": "unauthorized", "-": "busy"}.get(helper, "ok") if reachable == "1" else None,
              "booted": int(booted) if booted.isdigit() else None, "checked": int(checked)}
    wake, app, play, pos, meta = (fields[4:] + ["-"] * 5)[:5]
    if wake != "-":
        status["screen"] = {"Awake": "on", "Dreaming": "screensaver"}.get(wake, "off")
        status["app"] = None if app == "-" else app
        status["playback"] = PLAYBACK.get(play, "idle")
        status["position"] = int(pos) // 1000 if pos.isdigit() else None  # seconds into what's playing
        status["title"] = status["artist"] = status["album"] = None
        try:  # the media session's description: "Title, Artist, Album", "null" for a missing part;
            # split from the right, since a title is likelier to hold ", " than the other two
            parts = bytes.fromhex(meta).decode("utf-8", "replace").strip().rsplit(", ", 2)
        except ValueError:
            parts = []
        for key, value in zip(("title", "artist", "album"), parts):
            status[key] = None if value in ("", "null") else value
    return status


def watching(ip):
    """Has watchdog.sh read the screen, app and playback state for the next two minutes."""
    os.makedirs(STATE, exist_ok=True)
    path = os.path.join(STATE, ip + ".wanted")
    open(path, "a").close()
    os.utime(path)


def choices(device, settings):
    """What each setting can be set to; device details are left out while it can't be reached."""
    apps = catalog()
    by_package = {target.split("/")[0]: name for name, (target, _, _) in apps.items()}
    try:
        out = shell(device, "pm list packages; echo ---; dumpsys tv_input | grep -o 'hdmi_port=[0-9]*' | sort -u; "
                            "echo ---; getprop ro.build.version.sdk")
        launchable = adb_apps(device)
    except Failed:
        out, launchable = None, []
    parts = (out or "").split("---") + ["", ""]
    packages = set(re.findall(r"^package:(\S+)", parts[0], re.M)) if out else None
    hdmi = sorted(set(re.findall(r"hdmi_port=(\d+)", parts[1])), key=int)
    sdk = int(parts[2].strip()) if parts[2].strip().isdigit() else None

    targets = [{"value": "key:TV_INPUT_HDMI_" + n, "name": "HDMI " + n} for n in hdmi]
    for app in launchable:
        if app["name"].startswith("HDMI"):  # launcher shortcuts to the inputs; the keys above do the same
            continue
        package = app["id"].split("/")[0]
        targets.append({"value": by_package.get(package, package), "name": app["name"]})
    used = [settings["home_app"], *settings["buttons"].values()]
    targets += [{"value": v, "name": pretty(v)} for v in used if v and v not in {t["value"] for t in targets}]
    targets = list({t["value"]: t for t in targets}.values())

    def installed(name):
        return None if packages is None else apps[name][0].split("/")[0] in packages

    def fits(options):  # an app's sdk= option against the device's Android version, once known
        return sdk is None or not options.get("sdk", "").isdigit() or int(options["sdk"]) <= sdk

    buttons = [{"key": k, "name": n} for k, n in BUTTON_NAMES.items()]
    buttons += [{"key": k, "name": k} for k in settings["buttons"] if k not in BUTTON_NAMES]
    return {
        "device": packages is not None,
        "targets": targets,
        "buttons": buttons,
        "apps": [{"value": n, "name": pretty(n), "installed": installed(n)}
                 for n, (_, source, options) in apps.items()
                 if source.startswith(INSTALLABLE) and (fits(options) or n in settings["apps"])],
        # Preinstalled Appstore apps the device has, or that REMOVE already took off it
        "remove": [{"value": n, "name": pretty(n), "installed": installed(n)}
                   for n, (_, source, _) in apps.items() if source == "appstore"
                   and (n in settings["remove"] or installed(n) is not False)],
    }


def save_settings(device, req):
    """Writes the changed settings to firetv-<ip>.conf, where they win over firetv.conf and presets."""
    current, apps = current_settings(device), catalog()
    new = {}
    if "home_app" in req:
        new["HOME_APP"] = str(req["home_app"] or "")
    if "buttons" in req:
        buttons = req["buttons"] if isinstance(req["buttons"], dict) else {}
        if not all(BUTTON.fullmatch(str(k)) for k in buttons):
            raise Failed("bad button name")
        for value in buttons.values():
            if value and not (isinstance(value, str) and TARGET.fullmatch(value)):
                raise Failed("%s isn't an app, package or key:<KEYCODE>" % value)
        new["BUTTONS"] = " ".join("%s=%s" % (k, v) for k, v in buttons.items() if v)
    for key, field, allowed in (("APPS", "apps", INSTALLABLE), ("REMOVE", "remove", ("appstore",))):
        if field in req:
            if not isinstance(req[field], list):
                raise Failed("%s must be a list of app names" % field)
            names = list(dict.fromkeys(str(n) for n in req[field]))
            for n in names:
                if n not in apps or not apps[n][1].startswith(allowed):
                    raise Failed("%s isn't an app that can be %s here" % (n, "installed" if key == "APPS" else "removed"))
            new[key] = " ".join(names)
    for key, field, low, high in (("SCREENSAVER_START_MIN", "screensaver_start_min", 1, 240),
                                  ("SCREENSAVER_RUN_SEC", "screensaver_run_sec", 0, 3600)):
        if field in req:
            value = req[field]
            if isinstance(value, bool) or not isinstance(value, int) or not low <= value <= high:
                raise Failed("%s must be a whole number from %d to %d" % (field, low, high))
            new[key] = str(value)
    home_value = new.get("HOME_APP", "")
    if home_value and not TARGET.fullmatch(home_value):
        raise Failed("%s isn't an app, package or key:<KEYCODE>" % home_value)
    home = new.get("HOME_APP", current["home_app"])
    if home and (home in set(current["apps"]) - set(new.get("APPS", " ".join(current["apps"])).split())
                 or home in new.get("REMOVE", "").split()):
        raise Failed("%s opens on Home; choose another Home app first" % pretty(home))

    was = {"HOME_APP": current["home_app"], "BUTTONS": current["buttons"],
           "APPS": set(current["apps"]), "REMOVE": set(current["remove"]),
           "SCREENSAVER_START_MIN": str(current["screensaver_start_min"]),
           "SCREENSAVER_RUN_SEC": str(current["screensaver_run_sec"])}
    now = {"HOME_APP": new.get("HOME_APP"), "APPS": set(new.get("APPS", "").split()),
           "REMOVE": set(new.get("REMOVE", "").split()),
           "BUTTONS": dict(b.split("=", 1) for b in new.get("BUTTONS", "").split()),
           "SCREENSAVER_START_MIN": new.get("SCREENSAVER_START_MIN"),
           "SCREENSAVER_RUN_SEC": new.get("SCREENSAVER_RUN_SEC")}
    changed = {k: v for k, v in new.items() if now[k] != was[k]}
    if changed:
        write_conf(device.split(":")[0], changed)
        request_apply(device)
    return changed


def write_conf(ip, values):
    """Replaces the KEY="..." lines in firetv-<ip>.conf (or adds them), keeping everything else."""
    path = os.path.join(CONFIG_DIR, "firetv-%s.conf" % ip)
    try:
        with open(path) as f:
            lines = f.readlines()
    except FileNotFoundError:
        lines = ["# Settings for %s; the phone page's Settings change the lines below\n" % ip]
    if lines and not lines[-1].endswith("\n"):
        lines[-1] += "\n"
    for key, value in values.items():
        line = '%s="%s"\n' % (key, value)
        at = [i for i, text in enumerate(lines) if text.lstrip().startswith(key + "=")]
        if at:
            lines[at[-1]] = line  # the last one is the one that counts
        else:
            lines.append(line)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.writelines(lines)
    os.replace(tmp, path)


def request_apply(device, everything=False):
    """Makes the watchdog's next quick check a full one, which applies the settings. With everything,
    it also forgets what it applied before, so apps, screensaver and media are all done again."""
    flag(device, "apply", "all" if everything else "")


def flag(device, name, content=""):
    os.makedirs(STATE, exist_ok=True)
    path = os.path.join(STATE, "%s.%s" % (device.split(":")[0], name))
    with open(path + ".tmp", "w") as f:  # whole or absent: the watchdog may read it any moment
        f.write(content)
    os.replace(path + ".tmp", path)


# --- Requests ---

def keyboard_open(api):
    try:
        return api.keyboard().get("state") in ("visible", "text")
    except Failed:
        return False


# Amazon's quick menu (a held Home), top to bottom on a Fire OS 6 TV, and the sleep timer lengths it
# offers. The overlay takes the remote API's keys, but not ADB's `input keyevent`, which goes to the app
# underneath, so these need the page paired with the TV.
QUICK_MENU = ["profile", "channel_guide", "inputs", "apps", "sleep_timer", "picture", "sound"]
QUICK_PRETTY = {"profile": "Switch Profile", "channel_guide": "Channel Guide", "inputs": "Inputs", "apps": "Apps",
                "sleep_timer": "Sleep Timer", "picture": "Picture", "sound": "Sound"}
SLEEP_OPTIONS = [5, 10, 15, 30, 60, 90, 120, 150, 180]
# One key sequence at a time: two requests at once (a set and a clear back to back) interleave their keys.
MENU_LOCK = threading.Lock()


def native_sleep(device):
    """Seconds until Amazon's own sleep timer puts the TV to sleep, from the alarm list over ADB, or
    None when none is set. The timer lives in com.amazon.tv.quicksettings, which has no API."""
    out = shell(device, "dumpsys alarm")
    m = re.search(r"quicksettings\.action\.SLEEP\s*\n\s*type=\d+ whenElapsed=\+(\S+)", out)
    if not m:
        return None
    seconds = 0
    for n, unit in re.findall(r"(\d+)(ms|d|h|m|s)", m.group(1)):
        seconds += int(n) * {"d": 86400, "h": 3600, "m": 60, "s": 1, "ms": 0}[unit]
    return seconds


def quick_menu(api, item):
    """Opens the quick menu and picks an entry; the view stays open for the page's arrows and OK."""
    if not api.token:
        raise Failed("pair the page with the TV first (Pair, then the PIN); the quick menu needs the remote API")
    api.hold("home", 1.2)
    time.sleep(1.5)
    for _ in range(QUICK_MENU.index(item)):
        api.key("down")
        time.sleep(0.3)
    api.key("ok")
    time.sleep(1.5)


def set_native_sleep(device, api, minutes):
    """Sets Amazon's sleep timer (0 turns it off) through the quick menu. While a timer runs, its view
    is a countdown with one entry, Off, which goes back to the menu; otherwise it's the list of lengths.
    Picking a length leaves the countdown open with Off focused for about 19 s, so two Backs close it:
    a remote's OK meant for the app would turn the timer off, and the next request would start inside it."""
    running = native_sleep(device) is not None  # over ADB, before the keys go
    quick_menu(api, "sleep_timer")
    if running:
        api.key("ok")  # Off; Sleep Timer stays focused in the menu
        time.sleep(1.5)
        if not minutes:
            api.key("back")
            return
        api.key("ok")  # the list of lengths
        time.sleep(1.5)
    elif not minutes:
        api.key("back")
        time.sleep(0.5)
        api.key("back")
        return
    for _ in range(SLEEP_OPTIONS.index(minutes)):
        api.key("down")
        time.sleep(0.3)
    api.key("ok")
    time.sleep(1.5)
    api.key("back")  # the menu
    time.sleep(1)
    api.key("back")  # closed


def either(api, use_api, adb_fallback):
    """The API when paired (ADB if that fails), otherwise ADB."""
    if api.token:
        try:
            return use_api()
        except Failed as e:
            try:
                return adb_fallback()
            except Failed:
                raise e
    return adb_fallback()


def handle(path, device, req):
    api = Api(device)
    if path == "/status":
        paired = bool(api.token)
        kb = None
        if paired:
            try:
                kb = api.keyboard()
            except Failed:
                pass
        try:
            sleep_in = native_sleep(device)
        except Failed:
            sleep_in = None
        return {"paired": paired, "keyboard": kb, "sleep_in": sleep_in}
    if path == "/quickmenu":
        item = req.get("item")
        if item not in QUICK_MENU:
            raise Failed("unknown quick menu entry")
        with MENU_LOCK:
            quick_menu(api, item)
        return {"note": "%s is open on the TV; the arrows and OK here move through it" % QUICK_PRETTY[item]}
    if path == "/sleeptimer":
        minutes = req.get("minutes")
        if minutes not in (0, *SLEEP_OPTIONS):
            raise Failed("minutes must be 0 (off) or one of %s" % ", ".join(map(str, SLEEP_OPTIONS)))
        with MENU_LOCK:
            set_native_sleep(device, api, minutes)
            time.sleep(1)
            left = native_sleep(device)
        if bool(minutes) != (left is not None):
            raise Failed("the TV's menu didn't take it; try again with the TV awake and no dialog open")
        note = "The TV sleeps in %d min (Amazon's own timer)" % round(left / 60) if left else "Amazon's sleep timer is off"
        return {"note": note, "sleep_in": left}
    if path == "/pair/start":
        api.show_pin()
        return {"note": "Enter the PIN shown on the TV"}
    if path == "/pair/verify":
        api.verify(re.sub(r"\D", "", str(req.get("pin", ""))))
        return {"note": "Paired"}
    if path == "/pair/forget":
        try:
            os.remove(api.token_file)
        except OSError:
            pass
        return {"note": "Unpaired"}
    if path == "/text":
        text = str(req.get("text", ""))[:MAX_TEXT]
        if api.token and keyboard_open(api):
            api.set_text(text)  # replaces what's in the box
            note = None
            if req.get("enter"):
                api.play_pause()
        elif req.get("live"):
            return {"note": None}  # live typing only replaces an open keyboard's text
        else:
            note = adb_type(device, text)
            if req.get("enter"):
                adb_enter(device)
        return {"note": note}
    if path == "/key":
        key = req.get("key")
        if not isinstance(key, str):
            raise Failed("unknown key")
        if key == "enter":
            if api.token and keyboard_open(api):
                api.play_pause()
            else:
                adb_enter(device)
        elif key in ("backspace", "clear") and api.token and keyboard_open(api):
            text = api.keyboard().get("text") or ""
            api.set_text("" if key == "clear" else text[:-1])
        elif key == "clear":
            shell(device, "input keyevent " + CLEAR)
        elif key == "playpause":
            either(api, api.play_pause, lambda: shell(device, "input keyevent " + KEYS[key]))
        elif key == "wake":
            try:
                shell(device, "input keyevent " + KEYS[key])
            except Failed:
                api.wake()
        elif key in API_KEYS:
            either(api, lambda: api.key(key), lambda: shell(device, "input keyevent " + KEYS[key]))
        elif key in KEYS:
            shell(device, "input keyevent " + KEYS[key])
        else:
            raise Failed("unknown key")
        return {"note": None}
    if path == "/apps":
        try:
            apps = adb_apps(device)  # what's really installed, sideloaded apps too
        except Failed:
            if not api.token:
                raise
            return {"apps": api.apps()}
        if api.token:  # Amazon's names and icons where it knows the app
            try:
                known = {a["id"]: a for a in api.apps(installed_only=False)}
            except Failed:
                known = {}
            for app in apps:
                match = known.get(app["id"].split("/")[0])
                if match and not app["name"].startswith("HDMI"):
                    app["name"], app["icon"] = match["name"], match["icon"]
            apps.sort(key=lambda a: a["name"].lower())
        return {"apps": apps}
    if path == "/settings":
        watching(api.ip)
        settings = current_settings(device)
        reply = {"settings": settings, "status": watchdog_status(api.ip)}
        if req.get("choices", True):
            reply["choices"] = choices(device, settings)
        return reply
    if path == "/settings/save":
        changed = save_settings(device, req)
        return {"note": "Saved; the watchdog applies it within %d seconds" % FAST if changed else "No changes",
                "changed": sorted(changed)}
    if path == "/settings/apply":
        request_apply(device, everything=True)
        return {"note": "The watchdog applies everything again within %d seconds" % FAST}
    if path == "/settings/update":
        flag(device, "update")
        return {"note": "The watchdog installs any newer app releases within %d seconds; its log says which" % FAST}
    if path == "/launch":
        app = str(req.get("id", ""))
        url = req.get("url")
        if url is not None:  # a link or deep link, in the app that handles it (or the one in id)
            if not isinstance(url, str) or not re.fullmatch(r"[a-z][a-z0-9+.-]*:\S+", url, re.I):
                raise Failed("bad url")
            if app and not re.fullmatch(r"[\w.]+", app):
                raise Failed("bad app id")
            adb_launch_url(device, url, app or None)
            return {"note": None}
        if not re.fullmatch(r"[\w.]+(/[\w.$]+)?", app):
            raise Failed("bad app id")
        if "/" in app:
            adb_launch(device, app)
        else:
            either(api, lambda: api.launch(app), lambda: adb_launch(device, app))
        return {"note": None}
    if path == "/restart-remote":
        # Amazon's remote API (com.amazon.tv.turnstile) sometimes stops answering until it's restarted.
        shell(device, "am force-stop com.amazon.tv.turnstile")
        time.sleep(1)
        api.wake()  # the DIAL request that starts it
        return {"note": "The TV's remote API was restarted"}
    return None


class Handler(BaseHTTPRequestHandler):
    def allowed(self):
        if not PASSWORD:
            return True
        auth = self.headers.get("Authorization", "")
        try:
            given = base64.b64decode(auth[6:]).decode().partition(":")[2] if auth.startswith("Basic ") else ""
        except ValueError:
            given = ""
        if hmac.compare_digest(given.encode(), PASSWORD.encode()):
            return True
        self.send_response(401)
        self.send_header("WWW-Authenticate", 'Basic realm="Fire TV remote"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def do_GET(self):
        # The manifest and icons don't need the password: phones fetch them without it
        if self.path == "/manifest.webmanifest":
            return self.send(200, "application/manifest+json", json.dumps(MANIFEST).encode())
        if self.path in ICON_FILES:
            with open(os.path.join(ICONS, self.path[1:]), "rb") as f:
                return self.send(200, "image/png", f.read(), cache=True)
        if not self.allowed():
            return
        if self.path != "/":
            return self.reply(404, {"error": "not found"})
        self.send(200, "text/html; charset=utf-8", PAGE.replace("__DEVICES__", json.dumps(DEVICES)).encode())

    def do_POST(self):
        if not self.allowed():
            return
        # Another site open in someone's browser can't send keys: it can only post forms (not JSON)
        # without asking first, and cross-site requests carry a foreign Origin.
        if self.headers.get_content_type() != "application/json" or not self.same_site():
            return self.reply(403, {"error": "refused"})
        try:
            length = int(self.headers.get("Content-Length", 0))
            if length > 4 * MAX_TEXT:
                return self.reply(413, {"error": "too long"})
            req = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self.reply(400, {"error": "bad request"})
        if not isinstance(req, dict):
            return self.reply(400, {"error": "bad request"})
        device = req.get("device")
        if device not in DEVICES:
            return self.reply(400, {"error": "unknown device"})
        try:
            result = handle(self.path, device, req)
        except Failed as e:
            return self.reply(502, {"error": str(e)})
        except Exception as e:  # a bug; answer instead of dropping the connection
            print("%s: %s: %s" % (self.path, type(e).__name__, e), flush=True)
            return self.reply(500, {"error": "the watchdog hit an error: %s" % type(e).__name__})
        if result is None:
            return self.reply(404, {"error": "not found"})
        self.reply(200, result)

    def same_site(self):
        """Did the request come from this page? Browsers say so in Sec-Fetch-Site; older ones send an
        Origin, which is compared with the address the browser used: the Host header, or the one a
        reverse proxy passes on in X-Forwarded-Host when it rewrites Host."""
        if self.headers.get("Sec-Fetch-Site") in ("same-origin", "none"):
            return True
        origin = self.headers.get("Origin")
        if not origin:
            return True  # no browser involved
        hosts = {self.headers.get("Host", ""), self.headers.get("X-Forwarded-Host", "").split(",")[0].strip()}
        return urlsplit(origin).netloc in hosts

    def reply(self, code, data):
        self.send(code, "application/json", json.dumps(data).encode())

    def send(self, code, content_type, body, cache=False):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if cache:
            self.send_header("Cache-Control", "max-age=86400")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):  # quiet: the watchdog's log is for device events
        pass


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="theme-color" content="#f6f6f4" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#151515" media="(prefers-color-scheme: dark)">
<link rel="manifest" href="manifest.webmanifest">
<link rel="icon" href="icon-192.png">
<link rel="apple-touch-icon" href="apple-touch-icon.png">
<title>Fire TV remote</title>
<style>
:root { --bg: #f6f6f4; --fg: #1b1b1b; --muted: #6b6b6b; --card: #fff; --line: #d9d9d4; --accent: #2f6fdb; }
@media (prefers-color-scheme: dark) {
  :root { --bg: #151515; --fg: #ececec; --muted: #9a9a9a; --card: #222; --line: #383838; --accent: #6b9cff; }
}
* { box-sizing: border-box; }
body { margin: 0; padding: 16px; background: var(--bg); color: var(--fg);
       font: 16px/1.4 system-ui, sans-serif; max-width: 520px; margin-inline: auto; }
h1 { font-size: 1.2rem; margin: 0 0 12px; }
h2 { font-size: 1rem; margin: 20px 0 8px; }
select, textarea, input, button { font: inherit; color: inherit; background: var(--card);
                                  border: 1px solid var(--line); border-radius: 10px; }
select, textarea { width: 100%; padding: 10px; }
textarea { min-height: 88px; resize: vertical; margin-top: 10px; }
input[type=text] { padding: 10px; width: 7em; text-align: center; letter-spacing: .2em; }
input[type=number] { padding: 8px; width: 5em; }
.row { display: flex; gap: 8px; margin-top: 10px; align-items: center; flex-wrap: wrap; }
button { padding: 12px; flex: 1; min-height: 48px; touch-action: manipulation; }  /* quick taps don't zoom */
button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
button.link { flex: 0; background: none; border: none; color: var(--accent); padding: 4px; min-height: 0; }
label { display: flex; gap: 6px; align-items: center; color: var(--muted); }
.muted { color: var(--muted); font-size: .9rem; }
.pad { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin-top: 16px;
       user-select: none; -webkit-user-select: none; }
.apps { display: grid; grid-template-columns: repeat(auto-fill, minmax(96px, 1fr)); gap: 8px; }
.apps button { display: flex; flex-direction: column; align-items: center; gap: 6px; padding: 8px;
               font-size: .85rem; overflow-wrap: anywhere; }
.apps img { width: 100%; aspect-ratio: 16 / 9; object-fit: cover; border-radius: 6px; }
#status { min-height: 1.4em; margin-top: 10px; color: var(--muted); }
details { margin-top: 24px; border-top: 1px solid var(--line); padding-top: 8px; }
summary { font-weight: 600; padding: 8px 0; cursor: pointer; }
h3 { font-size: .95rem; margin: 18px 0 6px; }
label.field { flex-direction: column; align-items: stretch; gap: 4px; margin-top: 10px; color: var(--fg); }
.checks { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 6px; }
.checks label { color: var(--fg); }
.checks small { color: var(--muted); }
[hidden] { display: none !important; }
</style></head>
<body>
<h1>Fire TV remote</h1>
<select id="device" aria-label="Device"></select>
<div class="row">
  <span id="pairing" class="muted"></span>
  <button type="button" class="link" id="pair" hidden>Pair</button>
  <button type="button" class="link" id="forget" hidden>Unpair</button>
</div>
<div class="row" id="pinrow" hidden>
  <input type="text" id="pin" inputmode="numeric" maxlength="4" placeholder="PIN" aria-label="PIN">
  <button type="button" class="primary" id="verify">Pair</button>
</div>
<form id="form">
  <textarea id="text" placeholder="Select a text box on the TV, then type here" autocapitalize="off"
            autocomplete="off" spellcheck="false" aria-label="Text"></textarea>
  <div class="row">
    <label id="livelabel" hidden><input type="checkbox" id="live"> type live</label>
    <label><input type="checkbox" id="enter"> then press Enter</label>
  </div>
  <div class="row">
    <button type="submit" class="primary">Send</button>
    <button type="button" data-key="backspace">&#9003; Delete</button>
    <button type="button" data-key="clear">Clear field</button>
  </div>
</form>
<div class="pad">
  <button data-key="back">Back</button><button data-key="up" aria-label="Up">&#9650;</button><button data-key="home">Home</button>
  <button data-key="left" aria-label="Left">&#9664;</button><button data-key="ok">OK</button><button data-key="right" aria-label="Right">&#9654;</button>
  <button data-key="playpause" aria-label="Play or pause">&#9199;</button><button data-key="down" aria-label="Down">&#9660;</button><button data-key="enter">Enter</button>
</div>
<div class="row">
  <button data-key="voldown" aria-label="Volume down">Vol &minus;</button><button data-key="mute">Mute</button><button data-key="volup" aria-label="Volume up">Vol +</button>
  <button data-key="sleep">Sleep</button><button data-key="wake">Wake</button>
</div>
<div class="row" id="quick">
  <select id="sleepmin" aria-label="Amazon's sleep timer">
    <option value="0">Sleep timer off</option><option value="5">Sleep in 5 min</option><option value="10">Sleep in 10 min</option>
    <option value="15">Sleep in 15 min</option><option value="30">Sleep in 30 min</option><option value="60">Sleep in 60 min</option>
    <option value="90">Sleep in 90 min</option><option value="120">Sleep in 2 h</option><option value="150">Sleep in 2.5 h</option>
    <option value="180">Sleep in 3 h</option>
  </select><button id="sleepset">Set</button>
  <button data-menu="inputs">Inputs</button><button data-menu="picture">Picture</button><button data-menu="sound">Sound</button>
  <button data-menu="channel_guide">Guide</button><button data-menu="apps">Apps</button><button data-menu="profile">Profile</button>
</div>
<div id="sleepnote" class="muted"></div>
<div id="status" role="status"></div>
<h2>Apps</h2>
<div class="apps" id="apps"><span class="muted">Loading...</span></div>
<details id="settings">
  <summary>Settings</summary>
  <p id="health" class="muted"></p>
  <label class="field">Home button opens <select id="home"></select></label>
  <div id="buttons"></div>
  <p class="muted">On the Toshiba remote, app buttons 1 to 4 are Netflix, Prime Video, HBO and PS Vue.</p>
  <h3>Install</h3>
  <div class="checks" id="installs"></div>
  <h3>Remove</h3>
  <div class="checks" id="removes"></div>
  <div id="screensaver">
    <h3>Screensaver</h3>
    <label>Starts after <input type="number" id="ss-start" min="1" max="240" inputmode="numeric"> min idle</label>
    <label>The TV sleeps <input type="number" id="ss-run" min="0" max="3600" inputmode="numeric"> s later (0 = never)</label>
  </div>
  <div class="row">
    <button type="button" class="primary" id="save">Save</button>
    <button type="button" id="reapply">Apply again</button>
    <button type="button" id="update">Update apps</button>
  </div>
</details>
<script>
const devices = __DEVICES__;
const $ = (id) => document.getElementById(id);
const store = { get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } },
                set(k, v) { try { localStorage.setItem(k, v); } catch (e) {} } };
let paired = false;
for (const d of devices) $("device").add(new Option(d.replace(/:5555$/, ""), d));
if (devices.includes(store.get("device"))) $("device").value = store.get("device");
$("enter").checked = store.get("enter") === "1";
$("live").checked = store.get("live") !== "0";
$("enter").onchange = () => store.set("enter", $("enter").checked ? "1" : "0");
$("live").onchange = () => store.set("live", $("live").checked ? "1" : "0");

async function post(path, body, quiet) {
  if (!quiet) $("status").textContent = "Sending...";
  try {
    const res = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" },
                                    body: JSON.stringify({ device: $("device").value, ...body }) });
    const data = await res.json();
    if (!quiet || !res.ok) $("status").textContent = data.error || data.note || "Sent";
    return res.ok ? data : null;
  } catch (e) {
    $("status").textContent = "Can't reach the watchdog";
    return null;
  }
}

async function refresh() {
  const device = $("device").value;
  store.set("device", device);
  const s = await post("/status", {}, true);
  if (device !== $("device").value) return;  // switched TVs meanwhile; that load is on its way
  paired = !!(s && s.paired);
  $("pairing").textContent = paired ? "Paired: any text, live typing, app icons"
                                    : "Not paired: US keyboard characters only";
  $("pair").hidden = paired; $("forget").hidden = !paired; $("livelabel").hidden = !paired;
  $("pinrow").hidden = true;
  $("quick").querySelectorAll("button, select").forEach((b) => b.disabled = !paired);
  $("quick").title = paired ? "" : "Pair first: Amazon's quick menu takes the remote API's keys only";
  showSleep(s && s.sleep_in);
  const kb = s && s.keyboard;
  if (kb && kb.text && !$("text").value) $("text").value = kb.text;
  loadApps();
}

async function loadApps() {
  const box = $("apps");
  const device = $("device").value;
  box.replaceChildren(Object.assign(document.createElement("span"), { className: "muted", textContent: "Loading..." }));
  const data = await post("/apps", {}, true);
  if (device !== $("device").value) return;
  box.replaceChildren();
  for (const app of (data && data.apps) || []) {
    const b = document.createElement("button");
    if (app.icon) b.append(Object.assign(document.createElement("img"), { src: app.icon, alt: "", loading: "lazy" }));
    b.append(app.name);
    b.onclick = () => post("/launch", { id: app.id });
    box.append(b);
  }
  if (!box.children.length) box.append(Object.assign(document.createElement("span"), { className: "muted", textContent: "No apps found" }));
}

let liveTimer;
$("text").oninput = () => {
  if (!paired || !$("live").checked) return;
  clearTimeout(liveTimer);
  liveTimer = setTimeout(() => post("/text", { text: $("text").value, live: true }, true), 350);
};
$("form").onsubmit = async (e) => {
  e.preventDefault();
  clearTimeout(liveTimer);
  if (await post("/text", { text: $("text").value, enter: $("enter").checked }) && !paired) $("text").value = "";
};
$("text").onkeydown = (e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); $("form").requestSubmit(); } };
document.querySelectorAll("[data-key]").forEach((b) => b.onclick = async () => {
  await post("/key", { key: b.dataset.key });
  if (paired && (b.dataset.key === "clear" || b.dataset.key === "backspace")) {
    const s = await post("/status", {}, true);
    $("text").value = (s && s.keyboard && s.keyboard.text) || "";
  }
});
function showSleep(seconds) {
  $("sleepnote").textContent = seconds == null ? "" : "The TV sleeps in " + Math.round(seconds / 60) + " min (Amazon's own timer)";
}
$("sleepset").onclick = async () => {
  const data = await post("/sleeptimer", { minutes: Number($("sleepmin").value) });
  if (data) showSleep(data.sleep_in);
};
document.querySelectorAll("[data-menu]").forEach((b) => b.onclick = () => post("/quickmenu", { item: b.dataset.menu }));
$("pair").onclick = async () => { if (await post("/pair/start", {})) { $("pinrow").hidden = false; $("pin").focus(); } };
$("verify").onclick = async () => { if (await post("/pair/verify", { pin: $("pin").value })) refresh(); };
$("forget").onclick = async () => { await post("/pair/forget", {}); refresh(); };
$("device").onchange = () => { $("text").value = ""; refresh(); loadSettings(); };

function health(s, device) {
  if (!s) return "The watchdog hasn't checked this TV yet.";
  if (!s.reachable) return "The TV is asleep or off. You can still change settings; they apply when it's back.";
  if (s.adb === "unauthorized") return "Waiting for you to allow USB debugging on the TV screen (tick Always allow).";
  const parts = [s.adb === "busy" ? "Another computer has the TV's ADB connection"
                 : s.helper === true ? "Home and buttons active"
                 : s.helper_wanted === false ? "Amazon's home and the remote's buttons are stock"
                 : s.helper === false ? "Helper not running" : "Helper state unknown"];
  if (s.screen) parts.push((s.screen === "on" && { playing: "Playing", paused: "Paused" }[s.playback])
                           || { on: "Screen on", screensaver: "Screensaver", off: "Screen off" }[s.screen]);
  if (s.booted) parts.push("on since " + new Date(s.booted * 1000).toLocaleString([], { dateStyle: "short", timeStyle: "short" }));
  if (!device) parts.push("couldn't read its apps");
  return parts.join(" · ");
}
function select(choices, value, stock) {
  const s = document.createElement("select");
  s.add(new Option(stock, ""));
  for (const c of choices) s.add(new Option(c.name, c.value));
  s.value = value || "";
  return s;
}
function checks(box, choices, picked) {
  box.replaceChildren(...choices.map((c) => {
    const l = document.createElement("label");
    l.append(Object.assign(document.createElement("input"), { type: "checkbox", value: c.value, checked: picked.includes(c.value) }), c.name);
    if (c.installed) l.append(Object.assign(document.createElement("small"), { textContent: "installed" }));
    return l;
  }));
}
let settingsFor = null;  // the device whose settings the form shows; Save is off until it's loaded
async function loadSettings() {
  if (!$("settings").open) return;
  const device = $("device").value;
  settingsFor = null; $("save").disabled = true;
  $("health").textContent = "Loading...";
  const data = await post("/settings", {}, true);
  if (device !== $("device").value) return;  // switched TVs meanwhile; that load is on its way
  if (!data) { $("health").textContent = "Couldn't load the settings."; return; }
  const { settings, choices } = data;
  $("health").textContent = health(data.status, choices.device);
  $("home").replaceWith(Object.assign(select(choices.targets, settings.home_app, "Amazon's home screen"), { id: "home" }));
  $("buttons").replaceChildren(...choices.buttons.map((b) => {
    const l = Object.assign(document.createElement("label"), { className: "field" });
    l.append(b.name, Object.assign(select(choices.targets, settings.buttons[b.key], "What it normally does"), { name: b.key }));
    return l;
  }));
  checks($("installs"), choices.apps, settings.apps);
  checks($("removes"), choices.remove, settings.remove);
  // The watchdog sets the timing only while it manages the screensaver (Aerial Views installed).
  $("screensaver").hidden = !settings.apps.includes("aerialviews");
  $("ss-start").value = settings.screensaver_start_min ?? "";
  $("ss-run").value = settings.screensaver_run_sec ?? "";
  settingsFor = device; $("save").disabled = false;
}
$("settings").ontoggle = loadSettings;
$("save").onclick = async () => {
  if (settingsFor !== $("device").value) { $("status").textContent = "The settings are still loading"; return; }
  const picked = (id) => [...$(id).querySelectorAll("input:checked")].map((i) => i.value);
  const buttons = {};
  $("buttons").querySelectorAll("select").forEach((s) => { buttons[s.name] = s.value; });
  const body = { home_app: $("home").value, buttons, apps: picked("installs"), remove: picked("removes") };
  if (!$("screensaver").hidden) {
    Object.assign(body, { screensaver_start_min: $("ss-start").valueAsNumber, screensaver_run_sec: $("ss-run").valueAsNumber });
  }
  await post("/settings/save", body);
};
$("reapply").onclick = () => post("/settings/apply", {});
$("update").onclick = () => post("/settings/update", {});
let hiddenAt = 0;
document.addEventListener("visibilitychange", () => {  // an installed app stays open in the background
  if (document.hidden) hiddenAt = Date.now();
  else if (Date.now() - hiddenAt > 60000) refresh();
});
refresh();
</script>
</body></html>
"""


class DualStackServer(ThreadingHTTPServer):
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


if __name__ == "__main__":
    try:
        server = DualStackServer(("::", PORT), Handler)
    except OSError:  # no IPv6 in this container
        server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    server.serve_forever()
