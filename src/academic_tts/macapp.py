"""~/Applications/Academic TTS.app: a launcher that brings the menu bar control back.

Opening the app (Spotlight, Launchpad, Finder) asks launchd to start the menu bar agent;
if it is already running nothing happens. The bundle is a tiny shell launcher (no Dock
icon, no window), built without Xcode; the icon is drawn with AppKit from the same
waveform symbol the menu bar uses.
"""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
from pathlib import Path

APP = Path.home() / "Applications" / "Academic TTS.app"
BUNDLE_ID = "local.academic-tts.launcher"

LAUNCHER = """#!/bin/zsh
# Bring back the academic-tts menu bar control (started by launchd at login).
label=local.academic-tts.menubar
domain=gui/$(id -u)
plist="$HOME/Library/LaunchAgents/$label.plist"
if launchctl print "$domain/$label" >/dev/null 2>&1; then
  launchctl kickstart "$domain/$label"          # starts it if quit; no-op if running
elif [[ -f "$plist" ]]; then
  launchctl bootstrap "$domain" "$plist"
else
  osascript -e 'display alert "academic-tts is not installed" message "Run  atts install  in Terminal."'
fi
"""


def _icon_png(px: int, path: Path) -> None:
    from AppKit import (
        NSBezierPath,
        NSBitmapImageRep,
        NSCalibratedRGBColorSpace,
        NSColor,
        NSGraphicsContext,
        NSImage,
        NSImageSymbolConfiguration,
        NSMakeRect,
        NSPNGFileType,
    )

    rep = NSBitmapImageRep.alloc().initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel_(
        None, px, px, 8, 4, True, False, NSCalibratedRGBColorSpace, 0, 0)
    ctx = NSGraphicsContext.graphicsContextWithBitmapImageRep_(rep)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.setCurrentContext_(ctx)
    inset = px * 0.098  # macOS icon grid: 824/1024 body
    body = NSMakeRect(inset, inset, px - 2 * inset, px - 2 * inset)
    NSColor.colorWithSRGBRed_green_blue_alpha_(0.13, 0.15, 0.22, 1.0).setFill()
    NSBezierPath.bezierPathWithRoundedRect_xRadius_yRadius_(body, px * 0.18, px * 0.18).fill()
    config = NSImageSymbolConfiguration.configurationWithPointSize_weight_(px * 0.42, 0.3).configurationByApplyingConfiguration_(
        NSImageSymbolConfiguration.configurationWithHierarchicalColor_(NSColor.whiteColor()))
    symbol = NSImage.imageWithSystemSymbolName_accessibilityDescription_("waveform", None).imageWithSymbolConfiguration_(config)
    w, h = symbol.size()
    symbol.drawInRect_(NSMakeRect((px - w) / 2, (px - h) / 2, w, h))
    NSGraphicsContext.restoreGraphicsState()
    path.write_bytes(bytes(rep.representationUsingType_properties_(NSPNGFileType, {})))


def _build_icon(resources: Path) -> bool:
    iconset = resources / "AppIcon.iconset"
    try:
        iconset.mkdir(parents=True, exist_ok=True)
        for size in (16, 32, 128, 256, 512):
            _icon_png(size, iconset / f"icon_{size}x{size}.png")
            _icon_png(size * 2, iconset / f"icon_{size}x{size}@2x.png")
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(resources / "AppIcon.icns")], check=True, capture_output=True)
        return True
    except Exception:
        return False  # the app works with the generic icon too
    finally:
        shutil.rmtree(iconset, ignore_errors=True)


def install_app() -> Path:
    contents = APP / "Contents"
    (contents / "MacOS").mkdir(parents=True, exist_ok=True)
    (contents / "Resources").mkdir(parents=True, exist_ok=True)
    exe = contents / "MacOS" / "academic-tts-launcher"
    exe.write_text(LAUNCHER)
    exe.chmod(0o755)
    has_icon = _build_icon(contents / "Resources")
    info = {
        "CFBundleName": "Academic TTS",
        "CFBundleDisplayName": "Academic TTS",
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleExecutable": exe.name,
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": "1",
        "LSUIElement": True,  # no Dock icon, no menu: it only starts the menu bar agent
        "LSMinimumSystemVersion": "13.0",
        **({"CFBundleIconFile": "AppIcon"} if has_icon else {}),
    }
    with open(contents / "Info.plist", "wb") as fh:
        plistlib.dump(info, fh)
    # Let Finder/Spotlight pick up the new bundle and icon
    os.utime(APP)
    subprocess.run(["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                    "-f", str(APP)], capture_output=True)
    return APP


def remove_app() -> None:
    shutil.rmtree(APP, ignore_errors=True)
