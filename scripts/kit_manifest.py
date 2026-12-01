#!/usr/bin/env python3
"""Writes the manifest of Lamp's design kit (the slide design layer plan's item 7).

    python3 -I scripts/kit_manifest.py

Lists every file under Sources/LampBibleMacSupport/Resources/AnimationRuntime/kit/
with its SHA-256 into that folder's MANIFEST.json, in the shape three.js's
manifest has (`vendor_three.py`). A design drawing serves a kit file only by
that manifest, and refuses one whose bytes differ from it, so run this after
every change to the kit. `KitTests.theKitIsItsManifest` fails until it is.

It refuses a link, a hidden file and anything but a plain file or folder,
rather than list or skip one: the folder ships whole, so what is in it is
what is served or copied into the app.
"""

import hashlib
import json
import sys
from pathlib import Path

VERSION = "1"
ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "Sources" / "LampBibleMacSupport" / "Resources" / "AnimationRuntime" / "kit"
MANIFEST = "MANIFEST.json"


class KitError(RuntimeError):
    pass


def files(folder, prefix=""):
    for entry in sorted(folder.iterdir(), key=lambda path: path.name):
        name = prefix + entry.name
        if entry.name.startswith("."):
            raise KitError(f"{name} is hidden; remove it, since the kit ships whole")
        if entry.is_symlink():
            raise KitError(f"{name} is a link; the kit holds plain files only")
        if entry.is_dir():
            yield from files(entry, name + "/")
        elif entry.is_file():
            if name != MANIFEST:
                yield name, entry
        else:
            raise KitError(f"{name} is neither a file nor a folder")


def main():
    listed = {name: hashlib.sha256(path.read_bytes()).hexdigest() for name, path in files(KIT)}
    if not listed:
        raise KitError(f"{KIT.relative_to(ROOT)} holds no files")
    manifest = {"package": "lamp-kit", "version": VERSION, "files": listed}
    (KIT / MANIFEST).write_text(json.dumps(manifest, indent=1, sort_keys=True) + "\n")
    print(f"lamp-kit {VERSION}: {len(listed)} files, into {(KIT / MANIFEST).relative_to(ROOT)}")


if __name__ == "__main__":
    if len(sys.argv) != 1:
        sys.exit(__doc__)
    try:
        main()
    except KitError as error:
        sys.exit(f"kit_manifest: {error}")
