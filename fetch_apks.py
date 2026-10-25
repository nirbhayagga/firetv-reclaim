"""Download the latest sideloaded apps from their GitHub releases and verify GitHub's SHA-256 digests.

Usage: python3 -I fetch_apks.py <out-dir> <abi>   (abi from `getprop ro.product.cpu.abi`, e.g. armeabi-v7a)
Prints the path of each verified APK, one per line. Already-downloaded files that still match are reused.
"""
import hashlib
import json
import sys
import urllib.request
from pathlib import Path

# repo -> asset name test; {abi} is filled in per TV
APPS = {
    "spocky/miproja1": lambda n, abi: n.endswith(".apk"),  # Projectivy Launcher
    "damontecres/Wholphin": lambda n, abi: n == f"Wholphin-{abi}.apk",
    "truefedex/tv-bro": lambda n, abi: n.endswith("geckoExcluded.apk"),
    # "yuliskov/SmartTube": lambda n, abi: n.endswith(f"_{abi}.apk"),
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    out, abi = Path(sys.argv[1]), sys.argv[2]
    out.mkdir(parents=True, exist_ok=True)
    for repo, pick in APPS.items():
        release = json.load(urllib.request.urlopen(f"https://api.github.com/repos/{repo}/releases/latest"))
        asset = next((a for a in release["assets"] if pick(a["name"], abi)), None)
        if asset is None:
            sys.exit(f"{repo}: no asset for {abi} in {release['tag_name']}")
        expected = (asset.get("digest") or "").removeprefix("sha256:")
        if not expected:
            sys.exit(f"{repo}: GitHub published no digest for {asset['name']}, refusing to install it")
        dest = out / asset["name"]
        if not (dest.exists() and sha256(dest) == expected):
            urllib.request.urlretrieve(asset["browser_download_url"], dest)
            if sha256(dest) != expected:
                dest.unlink()
                sys.exit(f"{repo}: checksum mismatch for {asset['name']}")
        print(dest)


if __name__ == "__main__":
    main()
