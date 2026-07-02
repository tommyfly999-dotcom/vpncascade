#!/usr/bin/env bash
# vpncascade — CLI (устанавливается как /usr/local/bin/vpncascade из /usr/local/share/vpncascade).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/common.sh"

ROLE="$(state_get role 2>/dev/null || true)"

usage() {
  cat >&2 <<EOF
vpncascade — управление каскадом (роль: ${ROLE:-не установлено})

Общее:
  vpncascade status                 состояние этого сервера
  vpncascade repair                 проверить конфиг и перезапустить сервисы
  vpncascade help                   эта справка

Выход:
  vpncascade show-bundle            снова показать join-бандл
  vpncascade lock-msk <IP>          залочить порты ног только на egress-IP Москвы

Москва:
  vpncascade add-exit               добавить ещё один зарубежный выход (вставить бандл)
  vpncascade users                  список VPN-пользователей
  vpncascade add-user <имя> [proto] выпустить пользователя (proto: naive|ws|hy2|grpc|reality|all)
  vpncascade del-user <имя> [proto] отозвать
  vpncascade link <имя>             ссылки пользователя
  vpncascade sub <имя>              combined-sub URL (+QR)
  vpncascade client-bundle <имя>    бандл для Mac-клиента (vpn-up/down)
EOF
}

require_exit()   { [ "$ROLE" = exit ]   || die "команда только для сервера ВЫХОДА (роль: ${ROLE:-нет})"; }
require_moscow() { [ "$ROLE" = moscow ] || die "команда только для сервера МОСКВЫ (роль: ${ROLE:-нет})"; }

svc() { systemctl is-active "$1" 2>/dev/null || echo inactive; }

vc_status() {
  title "vpncascade status — роль: ${ROLE:-нет}"
  printf 'sing-box: %s\n' "$(svc sing-box)" >&2
  case "$ROLE" in
    exit)
      printf 'выход: %s (%s), ноги: %s\n' "$(state_get exit_ip)" "$(state_get mode)" "$(state_get legs)" >&2
      printf 'mita (mieru): %s\n' "$(svc mita)" >&2
      [ -f "$VC_ETC/pending-lock" ] && warn "порты ног ОТКРЫТЫ миру — выполни lock-msk <IP>" || printf 'firewall: залочено на %s\n' "$(state_get msk_ip)" >&2
      ;;
    moscow)
      printf 'mita-вход (mieru): %s\n' "$(svc mita)" >&2
      if need_cmd curl; then
        local sec; sec="$(python3 -c 'import json;print(json.load(open("/etc/sing-box/config.json"))["experimental"]["clash_api"].get("secret",""))' 2>/dev/null || true)"
        local hdr=(); [ -n "$sec" ] && hdr=(-H "Authorization: Bearer $sec")
        printf 'hop (текущий выход): ' >&2
        curl -fsS --max-time 4 "${hdr[@]}" http://127.0.0.1:9090/proxies/hop 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("now","?"))' 2>/dev/null >&2 || echo "?" >&2
      fi
      ;;
    *) warn "роль не определена — сервер, похоже, не устанавливался" ;;
  esac
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  status)      vc_status ;;
  repair)
    require_root
    log "sing-box check + restart…"
    if sing-box check -C /etc/sing-box; then systemctl restart sing-box && ok "sing-box перезапущен"; else err "конфиг sing-box битый — почини вручную (бэкапы в $VC_STATE/backups)"; fi
    for s in nginx mita vpn-exit-ctrl vpncascade-bot; do systemctl is-enabled "$s" >/dev/null 2>&1 && { systemctl restart "$s" 2>/dev/null && ok "$s перезапущен" || warn "$s не перезапустился"; }; done
    [ "$ROLE" = moscow ] && [ -x /usr/local/bin/vc-mon ] && { /usr/local/bin/vc-mon && ok "vc-mon обновил mon.json"; }
    ;;
  show-bundle) require_exit; cat "$VC_ETC/bundle.txt" ;;
  lock-msk)    require_root; require_exit; . "$HERE/exitlock.sh"; [ $# -ge 1 ] || die "укажи IP Москвы"; exit_lock_to "$1" "$VC_ETC/exit-secrets.json" ;;
  add-exit)    require_root; require_moscow; exec bash "$HERE/moscow-add-exit.sh" ;;
  users|list)  require_moscow; vpnuser list ;;
  add-user)    require_root; require_moscow; vpnuser add "$@" ;;
  del-user)    require_root; require_moscow; vpnuser del "$@" ;;
  link)        require_moscow; vpnuser link "$@" ;;
  sub)         require_moscow; vpnuser sub "$@" ;;
  client-bundle) require_moscow; [ -x "$HERE/../modules/vpnuser/client-bundle.py" ] && python3 "$HERE/../modules/vpnuser/client-bundle.py" "$@" || python3 "$VC_PY/client_bundle.py" "$@" ;;
  mieru-user)  require_root; require_moscow; python3 "$VC_PY/mieru_user.py" "$@" ;;
  help|-h|--help) usage ;;
  *) err "неизвестная команда: $cmd"; usage; exit 1 ;;
esac
