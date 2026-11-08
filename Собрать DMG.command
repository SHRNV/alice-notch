#!/bin/bash
cd "$(dirname "$0")"
{
  echo "=== $(date) ==="
  /bin/bash build.sh --dmg
  echo "EXIT CODE: $?"
} 2>&1 | tee build-dmg.log
echo
echo "Окно можно закрыть."
