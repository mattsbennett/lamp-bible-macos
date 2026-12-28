#!/usr/bin/env python3
"""Makes the disk image Lamp Bible for Mac is downloaded as.

    python3 scripts/make_dmg.py "build/export/Lamp Bible.app" build/Lamp-Bible-0.1.0.dmg

The window it opens has the app on the left, Applications on the right and
`scripts/dmg/background.tiff` behind them (drawn by `background.swift` beside
it). Finder reads that layout from the volume's `.DS_Store`, which is written
here rather than by driving Finder, so that the build opens no window and asks
for no permission. Signing and notarizing are left to the caller.
"""

import ctypes
import pathlib
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import time

VOLUME = "Lamp Bible"
WINDOW = (660, 420)
TITLE_BAR = 28
ICON_SIZE = 128
APP_AT, APPLICATIONS_AT = (180, 188), (480, 188)
BACKGROUND = pathlib.Path(__file__).parent / "dmg" / "background.tiff"


def run(*command):
    subprocess.run([str(part) for part in command], check=True, stdout=subprocess.DEVNULL)


def attach(image):
    """Mounts `image` out of Finder's sight: its device, and where it is."""
    said = subprocess.run(
        ["hdiutil", "attach", str(image), "-nobrowse", "-noautoopen", "-plist"],
        check=True, stdout=subprocess.PIPE).stdout
    entities = plistlib.loads(said)["system-entities"]
    # The disk itself is listed with its parts, and has the shortest name.
    device = min((entity["dev-entry"] for entity in entities), key=len)
    return device, pathlib.Path(next(e["mount-point"] for e in entities if e.get("mount-point")))


def detach(device):
    """Ejects `device`, which Spotlight can hold for a moment after a write."""
    for attempt in range(6):
        if subprocess.run(["hdiutil", "detach", device], stdout=subprocess.DEVNULL).returncode == 0:
            return
        time.sleep(2)
    raise SystemExit(f"{device} is still mounted: eject it with “hdiutil detach -force {device}”.")


def alias(path):
    """The alias record Finder finds the window's picture by."""
    services = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")
    reference = (ctypes.c_uint8 * 80)()
    handle = ctypes.c_void_p()
    status = services.FSPathMakeRef(str(path).encode(), ctypes.byref(reference), None)
    status = status or services.FSNewAlias(None, ctypes.byref(reference), ctypes.byref(handle))
    if status:
        raise SystemExit(f"No alias could be made for {path}: error {status}")
    services.GetAliasSize.restype = ctypes.c_long
    services.GetAliasSize.argtypes = [ctypes.c_void_p]
    size = services.GetAliasSize(handle)
    pointer = ctypes.cast(handle, ctypes.POINTER(ctypes.c_void_p)).contents.value
    return ctypes.string_at(pointer, size)


def record(name, code, kind, value):
    return (name, code, struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + kind + value)


def blob(data):
    return struct.pack(">I", len(data)) + data


def ds_store(background_alias):
    """A `.DS_Store` of one leaf: the window's settings and the two icons' places."""
    plist = lambda values: blob(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))
    place = lambda at: blob(struct.pack(">IIIHH", *at, 0xFFFFFFFF, 0xFFFF, 0))
    records = sorted([
        record(".", b"bwsp", b"blob", plist({
            "ShowPathbar": False, "ShowSidebar": False, "ShowStatusBar": False,
            "ShowTabView": False, "ShowToolbar": False, "ContainerShowSidebar": False,
            "SidebarWidth": 0,
            "WindowBounds": "{{200, 200}, {%d, %d}}" % (WINDOW[0], WINDOW[1] + TITLE_BAR),
        })),
        record(".", b"icvl", b"type", b"icnv"),
        record(".", b"icvp", b"blob", plist({
            "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": background_alias,
            "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
            "arrangeBy": "none", "iconSize": float(ICON_SIZE), "textSize": 13.0, "labelOnBottom": True,
            "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0,
            "scrollPositionX": 0.0, "scrollPositionY": 0.0,
            "showIconPreview": False, "showItemInfo": False,
        })),
        record(".", b"vSrn", b"long", struct.pack(">I", 1)),
        record("Applications", b"Iloc", b"blob", place(APPLICATIONS_AT)),
        record("Lamp Bible.app", b"Iloc", b"blob", place(APP_AT)),
    ], key=lambda item: (item[0].lower(), item[1]))

    # A buddy-allocated file. Every offset is from its fifth byte, and a
    # block's address holds its size in the low five bits, as a power of two.
    root_at, tree_at, leaf_at = (0x800, 11), (0x20, 5), (0x1000, 12)
    leaf = struct.pack(">II", 0, len(records)) + b"".join(item[2] for item in records)
    assert len(leaf) <= 1 << leaf_at[1], "The settings no longer fit in one leaf."
    tree = struct.pack(">IIIII", 2, 0, len(records), 1, 0x1000)
    addresses = [offset | power for offset, power in (root_at, tree_at, leaf_at)]
    root = struct.pack(">II", len(addresses), 0) + struct.pack(">256I", *addresses, *[0] * (256 - len(addresses)))
    root += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
    for power in range(32):
        free = [1 << power] if 6 <= power <= 10 or 13 <= power <= 30 else []
        root += struct.pack(f">I{len(free)}I", len(free), *free)
    file = bytearray(4 + leaf_at[0] + (1 << leaf_at[1]))
    file[0:4] = struct.pack(">I", 1)
    header = b"Bud1" + struct.pack(">III", root_at[0], 1 << root_at[1], root_at[0])
    for offset, data in ((0, header), (tree_at[0], tree), (root_at[0], root), (leaf_at[0], leaf)):
        file[4 + offset:4 + offset + len(data)] = data
    return bytes(file)


def main():
    app, image = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    with tempfile.TemporaryDirectory() as folder:
        folder = pathlib.Path(folder)
        contents = folder / "contents"
        (contents / ".background").mkdir(parents=True)
        shutil.copy(BACKGROUND, contents / ".background" / BACKGROUND.name)
        run("ditto", app, contents / "Lamp Bible.app")
        (contents / "Applications").symlink_to("/Applications")
        draft = folder / "draft.dmg"
        # Room for the settings, on top of what the files take.
        size = sum(f.lstat().st_blocks for f in contents.rglob("*")) * 512 // 2**20 + 40
        run("hdiutil", "create", "-volname", VOLUME, "-srcfolder", contents, "-fs", "HFS+",
            "-format", "UDRW", "-size", f"{size}m", draft)
        device, mounted = attach(draft)
        try:
            if mounted != pathlib.Path("/Volumes") / VOLUME:
                raise SystemExit(f"Eject the other “{VOLUME}” first: the picture is found by the volume's name.")
            settings = ds_store(alias(mounted / ".background" / BACKGROUND.name))
            (mounted / ".DS_Store").write_bytes(settings)
            shutil.rmtree(mounted / ".fseventsd", ignore_errors=True)
        finally:
            detach(device)
        run("hdiutil", "convert", draft, "-format", "UDZO", "-ov", "-o", image)


if __name__ == "__main__":
    main()
