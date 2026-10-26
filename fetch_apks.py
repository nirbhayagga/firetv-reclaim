"""Download apps from apps.conf and verify their SHA-256 checksums before printing their paths.

Usage: python3 -I fetch_apks.py <out-dir> <abi> <app> [app ...]   (abi from `getprop ro.product.cpu.abi`)
GitHub apps are checked against the digest GitHub publishes for each release asset, Kodi and VLC
against the .sha256 file on their download server. Prints the path of each verified APK, one per line.
Already-downloaded files that still match are reused; an app's older download is deleted when a
newer one replaces it. GITHUB_TOKEN, if set, raises GitHub's API rate limit (60 requests an hour without).
"""
import fnmatch
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.error
import urllib.request
from pathlib import Path

CATALOG = Path(__file__).with_name("apps.conf")
KODI_DIRS = {"armeabi-v7a": "arm", "arm64-v8a": "arm64-v8a"}
VLC_DIR = "https://download.videolan.org/pub/videolan/vlc-android/last/"
GITHUB_API = "https://api.github.com/"
TOKEN = os.environ.get("GITHUB_TOKEN", "")
INDEX = ".index.json"  # {app name: file name} of what's in the out dir, to prune old versions


def catalog():
    apps = {}
    for line in CATALOG.read_text().splitlines():
        parts = line.split("#", 1)[0].split()
        if len(parts) >= 3:  # name, package, source, then key=value options
            apps[parts[0]] = parts[2]
    return apps


def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "firetv-reclaim"})
    if url.startswith(GITHUB_API) and TOKEN:
        req.add_header("Authorization", "Bearer " + TOKEN)
    try:
        return urllib.request.urlopen(req, timeout=60)
    except urllib.error.HTTPError as e:
        if url.startswith(GITHUB_API) and e.code in (403, 429) and e.headers.get("X-RateLimit-Remaining") == "0":
            sys.exit("GitHub's API rate limit is used up; set GITHUB_TOKEN to raise it, or try again in an hour")
        sys.exit(f"{url}: HTTP {e.code} {e.reason}")
    except OSError as e:  # DNS, refused, timed out, TLS
        sys.exit(f"{url}: {getattr(e, 'reason', None) or e}")


def download(url, dest):
    tmp = dest.with_name(dest.name + ".part")
    with get(url) as res, open(tmp, "wb") as f:
        shutil.copyfileobj(res, f)
    tmp.replace(dest)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def github(spec, abi):
    """Returns (file name, url, sha256) of the newest release asset matching the pattern."""
    repo, pattern = spec.split(":", 1)
    pattern = pattern.replace("{abi}", abi)
    release = json.load(get(f"{GITHUB_API}repos/{repo}/releases/latest"))
    assets = sorted((a for a in release["assets"] if fnmatch.fnmatch(a["name"], pattern)), key=lambda a: a["name"])
    if not assets:
        sys.exit(f"{repo}: no asset matching {pattern} in {release['tag_name']}")
    asset = assets[0]
    expected = (asset.get("digest") or "").removeprefix("sha256:")
    if not expected:
        sys.exit(f"{repo}: GitHub published no digest for {asset['name']}, refusing to install it")
    return asset["name"], asset["browser_download_url"], expected


def kodi(abi):
    if abi not in KODI_DIRS:
        sys.exit(f"kodi: no build for {abi}")
    tag = json.load(get(f"{GITHUB_API}repos/xbmc/xbmc/releases/latest"))["tag_name"]
    name = f"kodi-{tag}-{abi}.apk"
    url = f"https://mirrors.kodi.tv/releases/android/{KODI_DIRS[abi]}/{name}"
    expected = get(url + ".sha256").read().decode().split()[0]
    return name, url, expected


def vlc(abi):
    """VideoLAN keeps the newest release in last/, one APK per ABI."""
    found = re.findall(rf'href="(VLC-Android-[\d.]+-{re.escape(abi)}\.apk)"', get(VLC_DIR).read().decode())
    if not found:
        sys.exit(f"vlc: no build for {abi}")
    name = found[0]
    expected = get(VLC_DIR + name + ".sha256").read().decode().split()[0]
    return name, VLC_DIR + name, expected


def source(spec, abi):
    if spec == "kodi":
        return kodi(abi)
    if spec == "vlc":
        return vlc(abi)
    return github(spec.removeprefix("github:"), abi)


def main():
    out, abi, names = Path(sys.argv[1]), sys.argv[2], sys.argv[3:]
    apps = catalog()
    for n in names:
        if n not in apps:
            sys.exit(f"unknown app {n}; apps.conf has {' '.join(apps)}")
        if not (apps[n].startswith("github:") or apps[n] in ("kodi", "vlc")):
            sys.exit(f"{n} comes from {apps[n]}, not a download; list it in APPSTORE instead")
    out.mkdir(parents=True, exist_ok=True)
    try:
        index = json.loads((out / INDEX).read_text())
    except (OSError, ValueError):
        index = {}
    for n in names:
        name, url, expected = source(apps[n], abi)
        dest = out / name
        if not (dest.exists() and sha256(dest) == expected):
            download(url, dest)
            if sha256(dest) != expected:
                dest.unlink()
                sys.exit(f"{n}: checksum mismatch for {name}")
        key = f"{n}@{abi}"  # devices of different ABIs share the folder
        if index.get(key) not in (None, name):  # a release with a new file name replaced the old one
            (out / index[key]).unlink(missing_ok=True)
        index[key] = name
        (out / INDEX).write_text(json.dumps(index, indent=1))
        print(dest)


if __name__ == "__main__":
    main()
