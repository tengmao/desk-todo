#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --configuration release --product DeskTodo "$@"
binary_dir="$(swift build --configuration release --show-bin-path "$@")"
mkdir -p dist
staging="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/ToDo.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m755 "$binary_dir/DeskTodo" "$app/Contents/MacOS/DeskTodo"
cp Packaging/Info.plist "$app/Contents/Info.plist"
if [[ "${DESK_TODO_PORTABLE:-0}" != "1" ]]; then
    python3 - "$app/Contents/Info.plist" "$PWD/reports/weekly" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info['DeskTodoWeeklyReportsDirectory'] = sys.argv[2]
path.write_bytes(plistlib.dumps(info))
PY
fi
cp Packaging/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
identity="${DESK_TODO_SIGN_IDENTITY:--}"
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
if [[ -e dist/ToDo.app ]]; then
    mv dist/ToDo.app "$staging/previous.app"
fi
if ! mv "$app" dist/ToDo.app; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" dist/ToDo.app
    fi
    exit 1
fi
printf '%s\n' "$PWD/dist/ToDo.app"
