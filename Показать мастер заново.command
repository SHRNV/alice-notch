#!/bin/bash
# Сбрасывает отметку «мастер пройден» и перезапускает «Алису в чёлке».
# Токен Яндекса, план квартиры и остальные настройки не трогает.
pkill -x AliceNotch 2>/dev/null
sleep 0.5
defaults delete dev.alicenotch.app onboardingDone 2>/dev/null
open "/Applications/Алиса в чёлке.app"
echo "✓ Мастер сброшен, приложение перезапущено. Окно Терминала можно закрыть."
