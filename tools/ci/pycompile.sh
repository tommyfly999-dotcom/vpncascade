#!/usr/bin/env bash
# CI: синтаксис всех python-файлов (*.py + скрипты с python-shebang: vc-mon, vpn-exit-ctrl, tgbot-admin, …).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
list="$(mktemp)"
find "$ROOT" -type f -not -path '*/.git/*' -print0 | while IFS= read -r -d '' f; do
  if [ "${f##*.}" = py ] || head -1 "$f" 2>/dev/null | grep -q 'python'; then printf '%s\0' "$f"; fi
done > "$list"
n="$(tr -cd '\0' < "$list" | wc -c | tr -d ' ')"
echo "py_compile: $n файлов"
xargs -0 python3 -m py_compile < "$list"
rm -f "$list"
echo "OK"
