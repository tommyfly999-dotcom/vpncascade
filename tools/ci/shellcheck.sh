#!/usr/bin/env bash
# CI: shellcheck по всем .sh (если shellcheck установлен).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if ! command -v shellcheck >/dev/null 2>&1; then
  echo "shellcheck не установлен — пропускаю (в CI ставится в раннере)"; exit 0
fi
n="$(find "$ROOT" -name '*.sh' -not -path '*/.git/*' | wc -l | tr -d ' ')"
echo "shellcheck: $n файлов"
# SC1091 (source не найден при статике), SC2155 (declare+assign) — допускаем
find "$ROOT" -name '*.sh' -not -path '*/.git/*' -print0 | xargs -0 shellcheck -e SC1091,SC2155 -S warning
echo "OK"
