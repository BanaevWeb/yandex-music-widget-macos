#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

open_app=false
archs=()
for option in "$@"; do
  case "$option" in
    --open) open_app=true ;;
    --universal) archs=(ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64') ;;
    *) echo "Использование: bash build.sh [--universal] [--open]" >&2; exit 2 ;;
  esac
done

if [[ "$(uname -s)" != Darwin ]]; then
  echo "Для сборки нужны macOS и Xcode." >&2
  exit 1
fi
xcodebuild -version >/dev/null || {
  echo "Установите и откройте полный Xcode перед сборкой." >&2
  exit 1
}

xcodebuild -project YandexMusicWidget.xcodeproj -scheme YandexMusicWidgetHost \
  -configuration Release -derivedDataPath .build ${archs[@]+"${archs[@]}"} build
product="$PWD/.build/Build/Products/Release/Yandex Music Widget.app"
test -d "$product/Contents/PlugIns/YandexMusicWidgetExtension.appex"
codesign --verify --deep --strict "$product"
mkdir -p build
ditto "$product" "$PWD/build/Yandex Music Widget.app"
echo "Готово: $PWD/build/Yandex Music Widget.app"
if $open_app; then open "$PWD/build/Yandex Music Widget.app"; fi
