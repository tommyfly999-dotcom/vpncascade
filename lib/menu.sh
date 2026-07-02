#!/usr/bin/env bash
# vpncascade — диспетчер ролей (запускается из install.sh после распаковки).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/common.sh"

ROLE=""; VC_DRYRUN=0; VC_REVIEW=0; export VC_NONINTERACTIVE="${VC_NONINTERACTIVE:-0}"
while [ $# -gt 0 ]; do
  case "$1" in
    --role) ROLE="${2:-}"; shift 2;;
    --role=*) ROLE="${1#*=}"; shift;;
    --dry-run) VC_DRYRUN=1; shift;;
    --review)  VC_REVIEW=1; shift;;
    --non-interactive) VC_NONINTERACTIVE=1; shift;;
    -h|--help)
      cat >&2 <<EOF
vpncascade — установщик каскадного VPN

Роли:
  --role exit     зарубежный сервер ВЫХОДА (ставится первым, печатает join-бандл)
  --role moscow   сервер ВХОДА «Москва» (принимает бандлы выходов)
  --role macos    клиентский набор для Mac (vpn-up/down/killswitch)

Флаги:
  --dry-run          отрендерить конфиги с фиктивными секретами + sing-box check, без изменений
  --review           показать дерево скриптов и выйти (для чтения перед запуском)
  --non-interactive  не задавать вопросов (брать дефолты/answers-файл)

Без --role показывается меню.
EOF
      exit 0;;
    *) warn "неизвестный флаг: $1"; shift;;
  esac
done
export VC_DRYRUN VC_NONINTERACTIVE

if [ "$VC_REVIEW" = 1 ]; then
  title "vpncascade — дерево (прочитай перед запуском)"
  ( cd "$VC_ROOT" && find . -type f -not -path './.git/*' | sort ) >&2
  exit 0
fi

os_detect

# dry-run — чистый рендер+валидация, без root и на любой платформе
if [ "$VC_DRYRUN" = 1 ]; then
  exec bash "$VC_ROOT/tools/render-dryrun.sh"
fi

# macOS → всегда клиентская ветка
if [ "$(uname -s)" = "Darwin" ]; then
  exec bash "$VC_CLIENT/macos/client-macos.sh" "$@"
fi

require_root
apt_install python3 curl ca-certificates openssl

# Уже установлено раньше? Предложить сервисные операции вместо переустановки.
if [ -f "$(state_file)" ] && [ "$(state_get role)" != "" ] && [ -z "$ROLE" ]; then
  existing="$(state_get role)"
  title "vpncascade уже установлен (роль: $existing)"
  if [ "$existing" = moscow ]; then
    printf '  1) Добавить выход (add-exit)\n  2) Добавить пользователя (add-user)\n  3) Проверить/починить (repair)\n  4) Статус\n  5) Переустановить роль moscow\n  6) Выход\n' >&2
    case "$(ask 'Выбор' '4')" in
      1) exec vpncascade add-exit;;
      2) n="$(ask 'Имя пользователя')"; exec vpncascade add-user "$n" all;;
      3) exec vpncascade repair;;
      4) exec vpncascade status;;
      5) ROLE=moscow;;
      *) exit 0;;
    esac
  else
    printf '  1) Показать бандл (show-bundle)\n  2) Залочить на Москву (lock-msk <IP>)\n  3) Проверить/починить (repair)\n  4) Статус\n  5) Переустановить роль exit\n  6) Выход\n' >&2
    case "$(ask 'Выбор' '4')" in
      1) exec vpncascade show-bundle;;
      2) ip="$(ask 'Egress-IP Москвы')"; exec vpncascade lock-msk "$ip";;
      3) exec vpncascade repair;;
      4) exec vpncascade status;;
      5) ROLE="exit";;
      *) exit 0;;
    esac
  fi
fi

if [ -z "$ROLE" ]; then
  title "Что ставим на этот сервер?"
  printf '  1) Москва — сервер ВХОДА (к нему подключаются клиенты)\n' >&2
  printf '  2) Выход  — зарубежный сервер (отдаёт трафик в интернет)\n' >&2
  printf '  3) Mac-клиент — показать команду установки\n' >&2
  case "$(ask 'Выбор (1/2/3)' '2')" in
    1) ROLE=moscow;;
    2) ROLE="exit";;
    3) ROLE=macos;;
    *) die "не понял выбор";;
  esac
fi

case "$ROLE" in
  exit)   exec bash "$VC_LIB/role-exit.sh";;
  moscow) exec bash "$VC_LIB/role-moscow.sh";;
  macos)
    title "Mac-клиент"
    cat >&2 <<EOF
На своём Mac выполни в терминале:

  curl -fsSL https://raw.githubusercontent.com/${VPNCASCADE_REPO:-tommyfly999-dotcom/vpncascade}/${VPNCASCADE_REF:-main}/install.sh | bash

Понадобится client-бандл, который печатает установщик Москвы:
  vpncascade client-bundle <имя-юзера>
EOF
    exit 0;;
  *) die "неизвестная роль: $ROLE";;
esac
