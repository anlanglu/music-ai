#!/bin/zsh
# Removes Composer from this Mac. Double-click it (Terminal opens), or run it with --yes to skip the questions
# and --delete-sessions to remove the sessions too. Safe to run twice.
APP="${COMPOSER_APP:-/Applications/Composer.app}"
SUPPORT="$HOME/Library/Application Support/Composer"
SESSIONS="$HOME/Music/Composer"
YES=0; SESS=0
for a in "$@"; do
    [ "$a" = "--yes" ] && YES=1
    [ "$a" = "--delete-sessions" ] && SESS=1
done

echo "This will remove Composer from this Mac:"
echo "  • $APP, and the Logic Pro plugin inside it"
echo "  • $SUPPORT   (downloaded models, added voices, singing models: $(du -sh "$SUPPORT" 2>/dev/null | cut -f1 || echo none))"
echo "  • Composer's settings, its saved hosted-model key and its log"
echo "Your sessions in $SESSIONS are kept unless you say otherwise."
if [ $YES -eq 0 ]; then
    read "?Uninstall? [y/N] " ok
    [[ "$ok" == [yY]* ]] || { echo "Nothing was changed."; exit 0; }
    if [ -d "$SESSIONS" ]; then
        read "?Also delete your sessions in $SESSIONS? [y/N] " s
        [[ "$s" == [yY]* ]] && SESS=1
    fi
fi

osascript -e 'tell application "Composer" to quit' >/dev/null 2>&1
sleep 1
[ -d "$APP/Contents/PlugIns/ComposerAU.appex" ] && pluginkit -r "$APP/Contents/PlugIns/ComposerAU.appex" 2>/dev/null
if [ -d "$APP" ]; then
    # to the Trash, so it can be put back; deleted outright if that fails
    osascript -e "tell application \"Finder\" to delete POSIX file \"$APP\"" >/dev/null 2>&1 || rm -rf "$APP"
fi
rm -rf "$SUPPORT" "$HOME/Library/Logs/Composer"
defaults delete local.musicai.texttomusic 2>/dev/null
security delete-generic-password -s Composer >/dev/null 2>&1
[ $SESS -eq 1 ] && rm -rf "$SESSIONS"
if pkgutil --pkg-info local.musicai.texttomusic >/dev/null 2>&1; then
    echo "The installer's receipt is still listed; remove it with: sudo pkgutil --forget local.musicai.texttomusic"
fi
echo "Composer was uninstalled.$([ $SESS -eq 0 ] && [ -d "$SESSIONS" ] && echo " Your sessions are still in $SESSIONS.")"
