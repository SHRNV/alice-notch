#!/bin/bash
# Диагностика виджета: регистрирует его в системе, перезапускает службу виджетов
# и пишет отчёт в widget-diag.log (в git не попадает).
cd "$(dirname "$0")/../.." || exit 1
APP="/Applications/AliceNotch.app"
APPEX="$APP/Contents/PlugIns/AliceWidgets.appex"
LOG="widget-diag.log"

{
  echo "=== $(date) ==="
  sw_vers
  echo
  echo "--- Есть ли виджет в приложении"
  ls -la "$APP/Contents/PlugIns" 2>&1

  echo
  echo "--- Подпись приложения и виджета"
  codesign -dv --verbose=2 "$APP" 2>&1 | grep -E "Identifier|Signature|TeamIdentifier|flags|Authority"
  codesign -dv --verbose=2 "$APPEX" 2>&1 | grep -E "Identifier|Signature|TeamIdentifier|flags|Authority"
  codesign --verify --deep --strict "$APP" 2>&1 && echo "verify: OK"
  echo "entitlements виджета:"
  codesign -d --entitlements - --xml "$APPEX" 2>/dev/null | plutil -p - 2>&1

  echo
  echo "--- Регистрация в системе (до)"
  pluginkit -mAvvv -i dev.alicenotch.app.widgets 2>&1
  echo "(все виджеты с alicenotch:)"
  pluginkit -mAvvv -p com.apple.widgetkit-extension 2>&1 | grep -i -A3 alicenotch

  echo
  echo "--- Регистрирую и включаю"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" 2>&1
  pluginkit -a "$APPEX" 2>&1
  pluginkit -e use -i dev.alicenotch.app.widgets 2>&1

  echo
  echo "--- Регистрация в системе (после)"
  pluginkit -mAvvv -i dev.alicenotch.app.widgets 2>&1

  echo
  echo "--- Перезапускаю службу виджетов и жду 20 секунд, пока она опросит виджеты"
  killall chronod 2>&1
  killall NotificationCenter 2>&1
  sleep 20

  echo
  echo "--- Журнал приложения и виджета (последние 10 минут)"
  log show --last 10m --style compact --info \
    --predicate 'subsystem == "dev.alicenotch" OR process == "AliceWidgets" OR (eventMessage CONTAINS[c] "dev.alicenotch.app.widgets" AND NOT eventMessage CONTAINS "extensionsPendingDescriptorRefetch")' 2>/dev/null \
    | tail -150
  echo
  echo "--- Что служба виджетов знает о наших виджетах"
  log show --last 2m --style compact --info --predicate 'process == "chronod" AND (eventMessage CONTAINS[c] "AliceMap" OR eventMessage CONTAINS[c] "AliceDevices" OR eventMessage CONTAINS[c] "AliceScenarios")' 2>/dev/null | tail -30

  echo
  echo "--- Отчёты о сбоях виджета"
  ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i -E "AliceWidgets|AliceNotch" | head -5
  CRASH=$(ls -t "$HOME/Library/Logs/DiagnosticReports"/AliceWidgets* 2>/dev/null | head -1)
  [ -n "$CRASH" ] && head -c 6000 "$CRASH"
} > "$LOG" 2>&1

echo "Готово (около 30 секунд). Отчёт сохранён в $LOG."
echo "Заодно ещё раз загляните в «Изменить виджеты…» — после перезапуска службы виджет может появиться."
echo
read -n 1 -s -r -p "Нажмите любую клавишу, чтобы закрыть…"
