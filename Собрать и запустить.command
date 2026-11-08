#!/bin/bash
cd "$(dirname "$0")"
{
  echo "=== $(date) ==="
  /bin/bash build.sh --install
  echo "EXIT CODE: $?"
} 2>&1 | tee build.log
echo
echo "Окно можно закрыть."
