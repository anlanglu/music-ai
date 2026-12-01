#!/bin/zsh
# Builds a self-contained Composer.app in dist/ (its own Python, the packages and the backend inside, nothing from this checkout's
# .venv) and wraps it in Composer.dmg and Composer.pkg.
#
#   zsh MusicAI/build_dist.sh                              ad-hoc signed: runs here, and on other Macs only after the user approves it
#   SIGN_IDENTITY="Developer ID Application: …" \
#   PKG_IDENTITY="Developer ID Installer: …" zsh MusicAI/build_dist.sh      signed for distribution (then notarize: DISTRIBUTING.md)
#
# What is not inside: language-model weights (the Setup window downloads them, or uses a hosted model), the music model (downloaded
# on first use), the singing models and their environments (soulx/README.md), and anything personal (sessions, added voices).
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
IDENTITY="${SIGN_IDENTITY:--}"
DIST="$ROOT/dist"
APP="$DIST/Composer.app"
RES="$APP/Contents/Resources"
rm -rf "$DIST"; mkdir -p "$DIST"

echo "== 1/5 the app"
APP_OUT="$APP" zsh MusicAI/build_app.sh >/dev/null

echo "== 2/5 Python (a relocatable copy of the one the project uses)"
PY_HOME="$("$ROOT/.venv/bin/python" -c 'import sys; print(sys.base_prefix)')"
[ -x "$PY_HOME/bin/python3.11" ] || { echo "needs the uv-managed Python 3.11 behind .venv (found $PY_HOME)"; exit 1; }
cp -R "$PY_HOME" "$RES/python"
rm -f "$RES/python/lib/python3.11/EXTERNALLY-MANAGED"

echo "== 3/5 packages"
BP="$RES/python/bin/python3.11"
uv pip install --quiet --python "$BP" -r requirements.txt
uv pip install --quiet --python "$BP" --no-deps ./anticipation
# what a running app never needs: bytecode caches, test suites, headers, static libraries, pip itself
find "$RES/python" -name __pycache__ -type d -prune -exec rm -rf {} +
find "$RES/python/lib/python3.11/site-packages" -type d \( -name tests -o -name test \) -prune -exec rm -rf {} + 2>/dev/null || true
rm -rf "$RES/python/lib/python3.11/site-packages/torch/include" "$RES/python/include" "$RES/python/share" 2>/dev/null || true
find "$RES/python" -name '*.a' -delete

echo "== 4/5 the backend"
mkdir -p "$RES/backend"
git ls-files '*.py' | grep -v '^\(tests\|anticipation\|review\)/' | grep -v '^soulx/' | while read -r f; do cp "$f" "$RES/backend/"; done
git ls-files soulx | while read -r f; do mkdir -p "$RES/backend/$(dirname "$f")"; cp "$f" "$RES/backend/$f"; done

echo "== 5/5 signing ($IDENTITY)"
if [ "$IDENTITY" = "-" ]; then
    FLAGS=(--force --sign -)
else
    FLAGS=(--force --timestamp --options runtime --sign "$IDENTITY")   # hardened runtime, as notarization needs
fi
ENT="$ROOT/MusicAI/Plugin/Composer.entitlements"
# every Mach-O file inside (libraries, extension modules, the interpreter) first, then the plugin, then the app
find "$RES/python" -type f \( -name '*.so' -o -name '*.dylib' -o -perm +111 \) | while read -r f; do
    file -b "$f" | grep -q 'Mach-O' && codesign "${FLAGS[@]}" "$f" 2>/dev/null || true
done
if [ "$IDENTITY" = "-" ]; then
    codesign "${FLAGS[@]}" --entitlements "$ROOT/MusicAI/Plugin/ComposerAU.entitlements" "$APP/Contents/PlugIns/ComposerAU.appex"
    codesign "${FLAGS[@]}" "$APP"
else
    codesign "${FLAGS[@]}" --entitlements "$ROOT/MusicAI/Plugin/ComposerAU.entitlements" "$APP/Contents/PlugIns/ComposerAU.appex"
    codesign "${FLAGS[@]}" --entitlements "$ENT" "$APP"
fi
codesign --verify --deep --strict "$APP" && echo "signature ok"

echo "== packaging"
# the disk image: the app, a link to Applications to drag it onto, and the uninstaller
STAGE="$DIST/dmg"; mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp "MusicAI/Uninstall Composer.command" "$STAGE/"; chmod +x "$STAGE/Uninstall Composer.command"
hdiutil create -quiet -volname Composer -srcfolder "$STAGE" -ov -format UDZO "$DIST/Composer.dmg"
rm -rf "$STAGE"
PKG_ARGS=(--component "$APP" --install-location /Applications)
[ -n "$PKG_IDENTITY" ] && PKG_ARGS+=(--sign "$PKG_IDENTITY")
pkgbuild "${PKG_ARGS[@]}" "$DIST/Composer.pkg" >/dev/null
du -sh "$APP" "$DIST/Composer.dmg" "$DIST/Composer.pkg"
