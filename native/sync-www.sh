#!/usr/bin/env bash
# Refresh native/www/ from the master web build in the parent folder.
# Mirrors the asset set used by ../deploy/deploy_prototype.py, EXCEPT:
#   - sw.js is intentionally NOT copied (service workers are not used
#     inside Capacitor; see README.md).
#   - manifest.webmanifest is intentionally NOT copied (PWA manifest is
#     ignored by the native shells; see README.md).
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"   # ~/workspace/sophia-no-mikata
NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
WWW_DIR="$NATIVE_DIR/www"

mkdir -p "$WWW_DIR/icons"

cp "$APP_DIR/index.html"            "$WWW_DIR/index.html"
cp "$APP_DIR/terms.html"            "$WWW_DIR/terms.html"
cp "$APP_DIR/privacy.html"          "$WWW_DIR/privacy.html"
# Splash source is native/assets/ (shipped in every package, centred-logo
# artwork ec7d5042), NOT the repo-root splash.jpg: the root file in the
# GitHub repo is the stale 2026-12-04 bottom-right artwork (996x1644,
# cc08e9c3) because no round package ever carried a root splash.jpg, and
# copying it here overwrote the centred www splash on every CI build,
# making the Web splash jump against the native LaunchScreen.
cp "$NATIVE_DIR/assets/splash.jpg"  "$WWW_DIR/splash.jpg"
cp "$APP_DIR/friend-versions/courses-light.js" "$WWW_DIR/courses-light.js"
cp "$APP_DIR/courses-rich-1.js"     "$WWW_DIR/courses-rich-1.js"
cp "$APP_DIR/courses-rich-2.js"     "$WWW_DIR/courses-rich-2.js"
cp "$APP_DIR/courses-rich-3.js"     "$WWW_DIR/courses-rich-3.js"
cp "$APP_DIR/courses-rich-4.js"     "$WWW_DIR/courses-rich-4.js"
cp "$APP_DIR/plan-meta.js"          "$WWW_DIR/plan-meta.js"  # team addition 2026-12-06 (plan/meeting/attendance model)
cp "$APP_DIR/deferred-regplan.js"   "$WWW_DIR/deferred-regplan.js"  # startup restructure 2026-12-10 (lazy registration-plan module)
cp "$APP_DIR/deferred-i18n.js"      "$WWW_DIR/deferred-i18n.js"  # startup restructure 2026-12-10 (lazy i18n module)
cp "$APP_DIR/icons/icon-192.png"    "$WWW_DIR/icons/icon-192.png"
cp "$APP_DIR/icons/icon-512.png"    "$WWW_DIR/icons/icon-512.png"
cp "$APP_DIR/icons/icon-180.png"    "$WWW_DIR/icons/icon-180.png"
mkdir -p "$WWW_DIR/leaflet"
cp "$APP_DIR/leaflet/leaflet.js"     "$WWW_DIR/leaflet/leaflet.js"
cp "$APP_DIR/leaflet/leaflet.css"    "$WWW_DIR/leaflet/leaflet.css"

echo "www/ refreshed:"
ls -la "$WWW_DIR" "$WWW_DIR/icons"
md5sum "$WWW_DIR/index.html"
