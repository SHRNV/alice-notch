#!/bin/bash
# Перерисовывает картинки и ролик в docs/images из настоящих видов приложения.
# Дом — вымышленный (Tools/DocsRenderer/DemoHome.swift): токен, план, фасты и настройки
# пользователя не читаются, в сеть ничего не отправляется.
# Нужны macOS 14+, Xcode и Python 3 с Pillow (python3 -m pip install Pillow).
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/home/Library/Application Support" "$WORK/frames" docs/images

# Настоящая связка ключей и точка входа приложения в сборку не попадают
cp Sources/AliceNotch/*.swift Tools/DocsRenderer/*.swift "$WORK/src/"
rm "$WORK/src/App.swift" "$WORK/src/Keychain.swift"

# Виджеты вне WidgetKit: размер задаём сами, данные читаем из временной папки
sed -e '/^@main$/d' \
    -e 's/@Environment(\\\.widgetFamily)/@Environment(\\.docsWidgetFamily)/' \
    -e 's/guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return nil }/guard let dir = getenv("ALICENOTCH_DOCS_HOME") else { return nil }/' \
    Sources/AliceWidgets/AliceWidgets.swift > "$WORK/src/AliceWidgets.swift"
if grep -q 'getpwuid(getuid())' "$WORK/src/AliceWidgets.swift"; then
    echo "✗ Не удалось изолировать данные виджетов — обновите sed в этом скрипте"; exit 1
fi
cat >> "$WORK/src/AliceWidgets.swift" <<'SWIFT'

private struct DocsWidgetFamilyKey: EnvironmentKey { static let defaultValue = WidgetFamily.systemMedium }
extension EnvironmentValues {
    var docsWidgetFamily: WidgetFamily {
        get { self[DocsWidgetFamilyKey.self] }
        set { self[DocsWidgetFamilyKey.self] = newValue }
    }
}
SWIFT

echo "→ Компилирую рендерер…"
xcrun swiftc -swift-version 5 -Onone -suppress-warnings -target "$(uname -m)-apple-macos14.0" \
    "$WORK"/src/*.swift -o "$WORK/AliceNotchDocs"

echo "→ Снимаю (около минуты)…"
ALICENOTCH_DOCS_HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" HOME="$WORK/home" \
    "$WORK/AliceNotchDocs" "$PWD/docs/images" "$WORK/frames" -AppleLanguages "(ru)" -AppleLocale ru_RU

echo "→ Собираю ролик…"
python3 scripts/make-demo.py "$WORK/frames" docs/images/demo.gif

echo "→ Сжимаю скриншоты…"
python3 - docs/images/panel-*.png docs/images/window-*.png docs/images/widgets.png <<'PY'
import sys
from PIL import Image
for path in sys.argv[1:]:
    shot = Image.open(path).convert("RGBA")
    image = Image.new("RGBA", shot.size, "white")   # скруглённые углы окна прозрачны
    image.alpha_composite(shot)
    image.convert("RGB").quantize(256, method=Image.Quantize.MAXCOVERAGE, kmeans=1).save(path, optimize=True)
PY
echo "✓ Готово: docs/images"
