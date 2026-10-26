"""Phone keyboard for the Fire TVs: a small web page that types text into the focused field over ADB.

Started by watchdog.sh when REMOTE_PORT is set. Shares the container's ADB server with the watchdog,
so it doesn't compete for the single network ADB client a Fire TV allows.
"""
import base64
import hmac
import json
import os
import shlex
import socket
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

ADB = os.environ.get("ADB", "adb")
PORT = int(os.environ.get("REMOTE_PORT", "8080"))
DEVICES = [d if ":" in d else d + ":5555" for d in os.environ.get("DEVICES", "").split()]
PASSWORD = os.environ.get("REMOTE_PASSWORD", "")  # asked by the browser once, with any user name
MAX_TEXT = 1000
# Keys the page can send besides enter and clear; anything else is refused.
KEYS = {"backspace": "KEYCODE_DEL", "back": "KEYCODE_BACK", "home": "KEYCODE_HOME",
        "up": "KEYCODE_DPAD_UP", "down": "KEYCODE_DPAD_DOWN", "left": "KEYCODE_DPAD_LEFT",
        "right": "KEYCODE_DPAD_RIGHT", "ok": "KEYCODE_DPAD_CENTER", "playpause": "KEYCODE_MEDIA_PLAY_PAUSE"}
CLEAR = "KEYCODE_MOVE_END" + " KEYCODE_DEL" * 80


def adb(device, *args, timeout=30):
    return subprocess.run([ADB, "-s", device, *args], capture_output=True, text=True, timeout=timeout)


def connect(device):
    if adb(device, "get-state", timeout=5).stdout.strip() == "device":
        return None
    out = subprocess.run([ADB, "connect", device], capture_output=True, text=True, timeout=10).stdout
    state = adb(device, "get-state", timeout=5)
    if state.stdout.strip() == "device":
        return None
    if "unauthorized" in out + state.stderr:
        return "allow USB debugging on the TV screen first"
    return "can't reach " + device + " (off, asleep or another computer has ADB)"


def type_text(device, text):
    # `input text` only knows the characters on a US keyboard, and reads %s as a space.
    typable = "".join(c for c in text if " " <= c <= "~")
    skipped = len(text) - len(typable)
    if typable:
        res = adb(device, "shell", "input text " + shlex.quote(typable.replace(" ", "%s")))
        if res.returncode != 0 or "Exception" in res.stdout + res.stderr:
            return "typing failed: " + (res.stderr or res.stdout).strip()[-200:]
    return "skipped %d character(s) it can't type" % skipped if skipped else None


def send_keys(device, keys):
    res = adb(device, "shell", "input keyevent " + keys)
    return None if res.returncode == 0 else "key failed: " + res.stderr.strip()[-200:]


def press_enter(device):
    # Amazon's on-screen keyboard reads Enter as "press the highlighted key"; its Next/Go is Play/Pause.
    ime = adb(device, "shell", "dumpsys input_method").stdout
    amazon = "mInputShown=true" in ime and "mCurMethodId=com.amazon" in ime
    return send_keys(device, "KEYCODE_MEDIA_PLAY_PAUSE" if amazon else "KEYCODE_ENTER")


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
        self.send_header("WWW-Authenticate", 'Basic realm="Fire TV keyboard"')
        self.send_header("Content-Length", "0")
        self.end_headers()
        return False

    def do_GET(self):
        if not self.allowed():
            return
        if self.path != "/":
            return self.reply(404, {"error": "not found"})
        body = PAGE.replace("__DEVICES__", json.dumps(DEVICES)).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        if not self.allowed():
            return
        # Another site open in someone's browser can't send keys: it can only post forms (not JSON)
        # without asking first, and cross-site requests carry a foreign Origin.
        origin = self.headers.get("Origin")
        if self.headers.get("Content-Type") != "application/json" or (
                origin and urlsplit(origin).netloc != self.headers.get("Host")):
            return self.reply(403, {"error": "refused"})
        try:
            length = int(self.headers.get("Content-Length", 0))
            if length > 4 * MAX_TEXT:
                return self.reply(413, {"error": "too long"})
            req = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self.reply(400, {"error": "bad request"})
        device = req.get("device")
        if device not in DEVICES:
            return self.reply(400, {"error": "unknown device"})
        error = connect(device)
        if error:
            return self.reply(503, {"error": error})
        if self.path == "/text":
            note = type_text(device, str(req.get("text", ""))[:MAX_TEXT])
            if not (note or "").startswith("typing failed") and req.get("enter"):
                note = press_enter(device) or note
        elif self.path == "/key" and req.get("key") == "enter":
            note = press_enter(device)
        elif self.path == "/key" and req.get("key") in KEYS:
            note = send_keys(device, KEYS[req["key"]])
        elif self.path == "/key" and req.get("key") == "clear":
            note = send_keys(device, CLEAR)
        else:
            return self.reply(404, {"error": "not found"})
        failed = note and ("failed" in note)
        self.reply(500 if failed else 200, {"error": note} if failed else {"note": note})

    def reply(self, code, data):
        body = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):  # quiet: the watchdog's log is for device events
        pass


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Fire TV keyboard</title>
<style>
:root { --bg: #f6f6f4; --fg: #1b1b1b; --muted: #6b6b6b; --card: #fff; --line: #d9d9d4; --accent: #2f6fdb; }
@media (prefers-color-scheme: dark) {
  :root { --bg: #151515; --fg: #ececec; --muted: #9a9a9a; --card: #222; --line: #383838; --accent: #6b9cff; }
}
* { box-sizing: border-box; }
body { margin: 0; padding: 16px; background: var(--bg); color: var(--fg);
       font: 16px/1.4 system-ui, sans-serif; max-width: 480px; margin-inline: auto; }
h1 { font-size: 1.2rem; margin: 0 0 12px; }
select, textarea, button { font: inherit; color: inherit; background: var(--card);
                           border: 1px solid var(--line); border-radius: 10px; }
select, textarea { width: 100%; padding: 10px; }
textarea { min-height: 88px; resize: vertical; margin-top: 10px; }
.row { display: flex; gap: 8px; margin-top: 10px; align-items: center; }
button { padding: 12px; flex: 1; min-height: 48px; }
button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
label { display: flex; gap: 6px; align-items: center; color: var(--muted); }
.pad { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin-top: 16px; }
#status { min-height: 1.4em; margin-top: 10px; color: var(--muted); }
</style></head>
<body>
<h1>Fire TV keyboard</h1>
<select id="device"></select>
<form id="form">
  <textarea id="text" placeholder="Select a text box on the TV, then type here" autocapitalize="off"
            autocomplete="off" spellcheck="false"></textarea>
  <div class="row">
    <label><input type="checkbox" id="enter"> then press Enter</label>
  </div>
  <div class="row">
    <button type="submit" class="primary">Send</button>
    <button type="button" data-key="backspace">&#9003; Delete</button>
    <button type="button" data-key="clear">Clear field</button>
  </div>
</form>
<div class="pad">
  <button data-key="back">Back</button><button data-key="up">&#9650;</button><button data-key="home">Home</button>
  <button data-key="left">&#9664;</button><button data-key="ok">OK</button><button data-key="right">&#9654;</button>
  <button data-key="playpause">&#9199;</button><button data-key="down">&#9660;</button><button data-key="enter">Enter</button>
</div>
<div id="status" role="status"></div>
<script>
const devices = __DEVICES__;
const $ = (id) => document.getElementById(id);
const store = { get(k) { try { return localStorage.getItem(k); } catch (e) { return null; } },
                set(k, v) { try { localStorage.setItem(k, v); } catch (e) {} } };
for (const d of devices) $("device").add(new Option(d.replace(/:5555$/, ""), d));
if (devices.includes(store.get("device"))) $("device").value = store.get("device");
$("enter").checked = store.get("enter") === "1";
$("device").onchange = () => store.set("device", $("device").value);
$("enter").onchange = () => store.set("enter", $("enter").checked ? "1" : "0");

async function post(path, body) {
  $("status").textContent = "Sending...";
  try {
    const res = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" },
                                    body: JSON.stringify({ device: $("device").value, ...body }) });
    const data = await res.json();
    $("status").textContent = data.error || data.note || "Sent";
    return res.ok;
  } catch (e) {
    $("status").textContent = "Can't reach the watchdog";
    return false;
  }
}
$("form").onsubmit = async (e) => {
  e.preventDefault();
  if (await post("/text", { text: $("text").value, enter: $("enter").checked })) $("text").value = "";
};
$("text").onkeydown = (e) => { if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); $("form").requestSubmit(); } };
document.querySelectorAll("[data-key]").forEach((b) => b.onclick = () => post("/key", { key: b.dataset.key }));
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
