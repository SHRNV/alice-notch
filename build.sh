#!/bin/bash
# Сборка «Алиса в чёлке» (AliceNotch.app) вместе с виджетами.
# Использование:  ./build.sh            — собрать в build/
#                 ./build.sh --install  — собрать и положить в /Applications
#                 ./build.sh --dmg      — универсальная сборка (Apple Silicon + Intel) в build/Алиса в чёлке.dmg
#
# С виджетом собирает Xcode (нужен полный Xcode из App Store) по проекту project.yml через XcodeGen —
# XcodeGen скрипт скачает сам. Если Xcode нет или сборка с виджетом не удалась — соберёт приложение
# без виджета, как раньше (хватает Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="AliceNotch"                 # имя папки приложения и исполняемого файла
DISPLAY_NAME="Алиса в чёлке"          # как приложение видно в Finder и «Программах» (InfoPlist.strings)
# Папка — латиницей: с «ё» в пути macOS не находит виджет в своём реестре
APP="build/${APP_NAME}.app"
OLD_APP="/Applications/${DISPLAY_NAME}.app"   # так приложение называлось в версиях 1.1–1.2
MODE="${1:-}"
WITH_WIDGET=0
VERSION="1.4"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"   # новый номер на каждую сборку — так macOS замечает новые виджеты
mkdir -p build

# --- Полный Xcode (для виджета) ---
find_xcode() {
    local dir
    dir="$(xcode-select -p 2>/dev/null || true)"
    if [[ "$dir" == *.app/Contents/Developer ]]; then echo "$dir"; return; fi
    for app in /Applications/Xcode.app /Applications/Xcode*.app; do
        if [ -d "$app/Contents/Developer" ]; then echo "$app/Contents/Developer"; return; fi
    done
}

# --- XcodeGen: генерирует проект Xcode из project.yml ---
find_xcodegen() {
    if command -v xcodegen >/dev/null 2>&1; then command -v xcodegen; return; fi
    local local_bin="$HOME/.local/xcodegen/bin/xcodegen"
    if [ ! -x "$local_bin" ]; then
        echo "→ Скачиваю XcodeGen (один раз)…" >&2
        local tmp; tmp="$(mktemp -d)"
        curl -fsSL "https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip" -o "$tmp/xcodegen.zip" \
            && unzip -q "$tmp/xcodegen.zip" -d "$tmp" || return 1
        # В архиве: <папка>/bin/xcodegen и <папка>/share/… — копируем папку целиком
        local found; found="$(find "$tmp" -type f -name xcodegen -path '*/bin/*' | head -1)"
        [ -n "$found" ] || return 1
        rm -rf "$HOME/.local/xcodegen"
        mkdir -p "$HOME/.local"
        cp -R "$(dirname "$(dirname "$found")")" "$HOME/.local/xcodegen" || return 1
        chmod +x "$local_bin" 2>/dev/null || true
        xattr -dr com.apple.quarantine "$HOME/.local/xcodegen" 2>/dev/null || true
    fi
    [ -x "$local_bin" ] && echo "$local_bin"
}

build_with_xcode() {
    local dev xcodegen archs
    dev="$(find_xcode)"
    [ -n "$dev" ] || { echo "   Полный Xcode не найден — виджет пропускаю"; return 1; }
    xcodegen="$(find_xcodegen)" || { echo "   Не удалось получить XcodeGen — виджет пропускаю"; return 1; }

    echo "→ Генерирую проект Xcode…"
    "$xcodegen" generate --spec project.yml --quiet || return 1

    archs="$(uname -m)"
    [[ "$MODE" == "--dmg" ]] && archs="arm64 x86_64"
    echo "→ Компилирую приложение и виджет (Xcode, $archs)…"
    DEVELOPER_DIR="$dev" xcodebuild \
        -project AliceNotch.xcodeproj -target AliceNotch -configuration Release \
        ARCHS="$archs" ONLY_ACTIVE_ARCH=NO \
        MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
        SYMROOT="$PWD/build/xcode" OBJROOT="$PWD/build/xcode/obj" \
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
        -quiet build > build/xcodebuild.log 2>&1 \
        || { echo "   Xcode не собрал проект — подробности в build/xcodebuild.log:"; grep -E "error:" build/xcodebuild.log | head -15 | sed 's/^/     /'; return 1; }

    rm -rf "$APP" "build/${DISPLAY_NAME}.app"
    ditto "build/xcode/Release/${APP_NAME}.app" "$APP"
    [ -d "$APP/Contents/PlugIns/AliceWidgets.appex" ] || { echo "   Виджет не попал в приложение"; return 1; }
    WITH_WIDGET=1
}

build_with_swiftpm() {
    echo "→ Компилирую (без виджета)…"
    local bin
    if [[ "$MODE" == "--dmg" ]] && swift build -c release --arch arm64 --arch x86_64; then
        bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
        echo "   универсальная сборка: $(lipo -archs "$bin" 2>/dev/null || echo '?')"
    else
        swift build -c release
        bin="$(swift build -c release --show-bin-path)/${APP_NAME}"
    fi
    echo "→ Собираю ${APP}…"
    rm -rf "$APP" "build/${DISPLAY_NAME}.app"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$bin" "$APP/Contents/MacOS/${APP_NAME}"
    sed -e "s/\$(MARKETING_VERSION)/$VERSION/" -e "s/\$(CURRENT_PROJECT_VERSION)/$BUILD_NUMBER/" \
        Resources/Info.plist > "$APP/Contents/Info.plist"
    if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi
    cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
    # Локальная подпись, чтобы macOS разрешила запуск и автозапуск
    codesign --force --deep --sign - "$APP"
}

if [[ "${NO_WIDGET:-}" != "1" ]] && build_with_xcode; then
    echo "   ✓ приложение с виджетами"
else
    build_with_swiftpm
fi

case "$MODE" in
  --install)
    echo "→ Устанавливаю в /Applications…"
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.5
    LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    # Старую копию с русским именем папки убираем и из реестра, и с диска
    if [ -d "$OLD_APP" ]; then
        "$LSREGISTER" -u "$OLD_APP" 2>/dev/null || true
        rm -rf "$OLD_APP"
    fi
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP" /Applications/
    if [ "$WITH_WIDGET" = 1 ]; then
        # Чтобы macOS сразу увидела виджет
        "$LSREGISTER" -f "/Applications/${APP_NAME}.app" 2>/dev/null || true
        pluginkit -a "/Applications/${APP_NAME}.app/Contents/PlugIns/AliceWidgets.appex" 2>/dev/null || true
        killall chronod 2>/dev/null || true
    fi
    open "/Applications/${APP_NAME}.app"
    echo "✓ Готово: «${DISPLAY_NAME}» установлено в «Программы» и запущено"
    if [ "$WITH_WIDGET" = 1 ]; then
        echo "  Виджеты: правый клик по рабочему столу → «Изменить виджеты…» → «Алиса в чёлке»"
    fi
    ;;
  --dmg)
    echo "→ Упаковываю DMG…"
    STAGE="build/dmg"
    DMG="build/${DISPLAY_NAME}.dmg"   # имя файла DMG — только для скачивания, на виджет не влияет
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
4. Виджеты (macOS 14+): правый клик по рабочему столу → «Изменить виджеты…» → «Алиса в чёлке».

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
