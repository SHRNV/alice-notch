#!/bin/bash
# Создаёт приватный репозиторий alice-notch на GitHub и выкладывает туда исходники.
# Повторный запуск — сохраняет и отправляет новые изменения.
cd "$(dirname "$0")" || exit 1

REPO="alice-notch"
DESCRIPTION="Алиса в чёлке — «Дом с Алисой» в чёлке MacBook: 3D-карта квартиры, сценарии, устройства"

fail() { echo; echo "✗ $1"; echo; read -n 1 -s -r -p "Нажмите любую клавишу, чтобы закрыть…"; exit 1; }

echo "→ Проверяю git…"
command -v git >/dev/null 2>&1 || fail "Нет git. Установите Xcode Command Line Tools: xcode-select --install"

# --- GitHub CLI (gh): официальная утилита GitHub для входа и создания репозитория ---
GH="$(command -v gh)"
if [ -z "$GH" ] && [ -x "$HOME/.local/gh/bin/gh" ]; then GH="$HOME/.local/gh/bin/gh"; fi
if [ -z "$GH" ]; then
    if command -v brew >/dev/null 2>&1; then
        echo "→ Ставлю GitHub CLI через Homebrew…"
        brew install gh || fail "Не удалось установить gh через Homebrew"
        GH="$(command -v gh)"
    else
        echo "→ Скачиваю GitHub CLI с github.com/cli/cli…"
        ARCH=$([ "$(uname -m)" = "arm64" ] && echo arm64 || echo amd64)
        URL=$(curl -fsSL https://api.github.com/repos/cli/cli/releases/latest \
              | grep -o "https://[^\"]*macOS_${ARCH}\.zip" | head -1)
        [ -n "$URL" ] || fail "Не нашёл загрузку GitHub CLI. Установите его вручную: https://cli.github.com"
        TMP=$(mktemp -d)
        curl -fsSL "$URL" -o "$TMP/gh.zip" && unzip -q "$TMP/gh.zip" -d "$TMP" || fail "Не удалось скачать GitHub CLI"
        mkdir -p "$HOME/.local/gh"
        cp -R "$TMP"/gh_*/* "$HOME/.local/gh/"
        GH="$HOME/.local/gh/bin/gh"
        xattr -dr com.apple.quarantine "$HOME/.local/gh" 2>/dev/null
    fi
fi
[ -x "$GH" ] || fail "GitHub CLI не установился"

# --- Вход в GitHub (один раз: откроется браузер и попросит код) ---
if ! "$GH" auth status >/dev/null 2>&1; then
    echo
    echo "→ Вход в GitHub. Скопируйте одноразовый код, нажмите Enter — откроется браузер, вставьте код и подтвердите."
    "$GH" auth login --hostname github.com --git-protocol https --web || fail "Вход в GitHub не удался"
fi
"$GH" auth setup-git >/dev/null 2>&1

# --- Локальный репозиторий ---
if [ ! -d .git ]; then
    echo "→ Создаю репозиторий…"
    git init -q -b main || fail "git init не сработал"
fi
if [ -z "$(git config user.name)" ]; then
    NAME=$("$GH" api user --jq '.name // .login' 2>/dev/null)
    git config user.name "${NAME:-Kirill Sharonov}"
fi
if [ -z "$(git config user.email)" ]; then
    # Адрес-заглушка GitHub: настоящая почта в истории не светится
    ID=$("$GH" api user --jq '.id' 2>/dev/null); LOGIN=$("$GH" api user --jq '.login' 2>/dev/null)
    git config user.email "${ID}+${LOGIN}@users.noreply.github.com"
fi

git add -A
if git diff --cached --quiet; then
    echo "→ Новых изменений нет"
else
    if git rev-parse HEAD >/dev/null 2>&1; then
        MSG="Обновление $(date '+%d.%m.%Y %H:%M')"
    else
        MSG="Алиса в чёлке 1.1: панель в чёлке, 3D-карта, сценарии, все типы устройств"
    fi
    git commit -q -F - <<EOF || fail "Не удалось сохранить изменения (git commit)"
$MSG

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01R59WrZSXJqwKabLacxgGDb
EOF
    echo "→ Сохранено: $MSG"
fi

# --- Репозиторий на GitHub ---
if git remote get-url origin >/dev/null 2>&1; then
    echo "→ Отправляю на GitHub…"
    git push -q -u origin main || fail "git push не удался"
else
    LOGIN=$("$GH" api user --jq '.login' 2>/dev/null)
    if [ -n "$LOGIN" ] && "$GH" repo view "$LOGIN/$REPO" >/dev/null 2>&1; then
        # Репозиторий уже создан на сайте — просто подключаем его
        echo "→ Нашёл репозиторий $LOGIN/$REPO, отправляю код…"
        git remote add origin "https://github.com/$LOGIN/$REPO.git" || fail "Не удалось подключить репозиторий"
        git push -q -u origin main || fail "git push не удался (если в репозитории уже есть файлы — пришлите текст ошибки)"
    else
        echo "→ Создаю приватный репозиторий $REPO на GitHub…"
        "$GH" repo create "$REPO" --private --description "$DESCRIPTION" --source . --remote origin --push \
            || fail "Не удалось создать репозиторий $REPO"
    fi
fi

WEB=$("$GH" repo view --json url --jq .url 2>/dev/null)
echo
echo "✓ Готово: ${WEB:-репозиторий на GitHub}"
[ -n "$WEB" ] && open "$WEB"
echo
read -n 1 -s -r -p "Нажмите любую клавишу, чтобы закрыть…"
