#!/bin/bash
# Сборка «Алиса в чёлке.app». Нужны Xcode Command Line Tools: xcode-select --install
# Использование:  ./build.sh            — собрать в build/
#                 ./build.sh --install  — собрать и положить в /Applications
#                 ./build.sh --dmg      — универсальная сборка (Apple Silicon + Intel) в build/Алиса в чёлке.dmg
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="AliceNotch"                 # имя исполняемого файла (Swift-продукт)
DISPLAY_NAME="Алиса в чёлке"          # как приложение видно в Finder и «Программах»
APP="build/${DISPLAY_NAME}.app"
MODE="${1:-}"

echo "→ Компилирую…"
if [[ "$MODE" == "--dmg" ]] && swift build -c release --arch arm64 --arch x86_64; then
    BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
    echo "   универсальная сборка: $(lipo -archs "$BIN" 2>/dev/null || echo '?')"
else
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)/${APP_NAME}"
fi

echo "→ Собираю ${APP}…"
rm -rf "$APP" "build/${APP_NAME}.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi

# Локальная подпись, чтобы macOS разрешила запуск и автозапуск
codesign --force --deep --sign - "$APP"

case "$MODE" in
  --install)
    echo "→ Устанавливаю в /Applications…"
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.5
    # Старое имя бандла больше не нужно
    rm -rf "/Applications/${APP_NAME}.app" "/Applications/${DISPLAY_NAME}.app"
    cp -R "$APP" /Applications/
    open "/Applications/${DISPLAY_NAME}.app"
    echo "✓ Готово: /Applications/${DISPLAY_NAME}.app запущено"
    ;;
  --dmg)
    echo "→ Упаковываю DMG…"
    STAGE="build/dmg"
    DMG="build/${DISPLAY_NAME}.dmg"
    rm -rf "$STAGE" "$DMG"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Программы"
    cat > "$STAGE/Как установить.txt" <<'TXT'
Алиса в чёлке
«Дом с Алисой» прямо в чёлке MacBook.

1. Перетащите «Алиса в чёлке» в папку «Программы».
2. Первый запуск: в «Программах» нажмите на «Алиса в чёлке» правой кнопкой → «Открыть» → «Открыть».
   (Приложение не из App Store, поэтому macOS спросит один раз.)
   Если macOS всё равно не даёт открыть: Системные настройки → Конфиденциальность и безопасность →
   внизу «Алиса в чёлке заблокировано» → «Всё равно открыть».
3. Дальше всё подскажет мастер: подключение Яндекса, план квартиры, как пользоваться.

Нужна macOS 13 или новее.
TXT
    hdiutil create -volname "${DISPLAY_NAME}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
    rm -rf "$STAGE"
    echo "✓ Готово: $DMG ($(du -h "$DMG" | cut -f1))"
    open -R "$DMG"
    ;;
  *)
    echo "✓ Готово: $APP  (запуск: open $APP)"
    ;;
esac
