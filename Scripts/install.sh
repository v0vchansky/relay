#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target="$HOME/Applications/Relay.app"
if [[ -e "$target" || -L "$target" ]]; then
    id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" || true)
    if [[ "$id" != io.github.v0vchansky.relay || -L "$target" ]]; then
        echo "В $target уже есть другое приложение. Переместите его вручную." >&2
        exit 1
    fi
    if pgrep -x Relay >/dev/null; then
        echo "Сначала завершите Relay через меню и повторите установку." >&2
        exit 1
    fi
fi
Scripts/build.sh
mkdir -p "$HOME/Applications"
stage=$(mktemp -d "$HOME/Applications/.relay-install.XXXXXX")
ditto .build/Relay.app "$stage/Relay.app"
codesign --verify --deep --strict "$stage/Relay.app"
if [[ -e "$target" ]]; then mv "$target" "$stage/Previous.app"; fi
if ! mv "$stage/Relay.app" "$target"; then
    if [[ -d "$stage/Previous.app" ]]; then mv "$stage/Previous.app" "$target"; fi
    exit 1
fi
if [[ -d "$stage/Previous.app" ]]; then mv "$stage/Previous.app" "$HOME/.Trash/Relay-$(date +%s).app"; fi
rmdir "$stage"
echo "Установлено: $target"
open "$target"
