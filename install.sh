#!/usr/bin/env bash
# vpncascade — установщик каскадного VPN. Единственная curl|bash-цель.
#
#   Сервер:  curl -fsSL https://raw.githubusercontent.com/tommyfly999-dotcom/vpncascade/main/install.sh | bash
#   Mac:     то же (uname=Darwin → ветка клиента)
#
# Безопаснее (рекомендуется прочитать перед запуском):
#   curl -fsSL .../install.sh -o vc.sh ; less vc.sh ; bash vc.sh
#
# Пиннинг версии (прод):   VPNCASCADE_REF=v1.0.0 bash -c "$(curl -fsSL .../install.sh)"
# Флаги проброса в меню:   --role exit|moscow|macos | --dry-run | --review | --non-interactive
set -euo pipefail

REPO_SLUG="${VPNCASCADE_REPO:-tommyfly999-dotcom/vpncascade}"
REF="${VPNCASCADE_REF:-main}"

# Уже в распакованном чекауте? (лежим рядом с lib/menu.sh) → запускаем напрямую.
SELF_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -n "$SELF_DIR" ] && [ -f "$SELF_DIR/lib/menu.sh" ]; then
  exec bash "$SELF_DIR/lib/menu.sh" "$@"
fi

# Иначе (piped через curl) — качаем закреплённый tarball, проверяем, распаковываем, запускаем.
command -v curl >/dev/null 2>&1 || { echo "нужен curl"; exit 1; }
command -v tar  >/dev/null 2>&1 || { echo "нужен tar";  exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/vpncascade.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TARBALL_URL="https://github.com/${REPO_SLUG}/archive/${REF}.tar.gz"

echo "• vpncascade: качаю ${REPO_SLUG}@${REF}"
if ! curl -fsSL "$TARBALL_URL" -o "$WORK/src.tgz"; then
  echo "✗ не удалось скачать $TARBALL_URL"
  echo "  проверь, что репозиторий ПУБЛИЧНЫЙ и REF существует (ветка/тег)."
  exit 1
fi

# Целостность: печатаем sha256 архива (для сверки, если раздаёшь ссылку с хешем).
if command -v sha256sum >/dev/null 2>&1; then
  echo "• sha256(src.tgz) = $(sha256sum "$WORK/src.tgz" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  echo "• sha256(src.tgz) = $(shasum -a 256 "$WORK/src.tgz" | awk '{print $1}')"
fi

tar -xzf "$WORK/src.tgz" -C "$WORK"
# -mindepth 1: не сматчить сам $WORK (его имя тоже содержит "vpncascade")
TOP="$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name "*vpncascade*" | head -1)"
[ -n "$TOP" ] || TOP="$(find "$WORK" -mindepth 1 -maxdepth 1 -type d | head -1)"
[ -f "$TOP/lib/menu.sh" ] || { echo "✗ распакованный архив без lib/menu.sh"; exit 1; }

exec bash "$TOP/lib/menu.sh" "$@"
