#!/usr/bin/env bash
# vpncascade — дашборд-монитор + переключатель выхода НА МОСКВЕ (self-hosted, без внешнего VDS).
# Коллектор vc-mon (таймер) пишет mon.json; vpn-exit-ctrl отдаёт дашборд + /set (clash). В domain-режиме
# доступ по секретному пути за basic-auth; в reality-режиме — только localhost (через SSH-туннель).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
require_root
title "Дашборд-монитор + переключатель выхода"

install -d -m755 /usr/local/share/vpncascade
install -m755 "$HERE/vc-mon" /usr/local/bin/vc-mon
install -m644 "$HERE/dashboard.html" /usr/local/share/vpncascade/dashboard.html
install -m755 "$ROOT/modules/switch/vpn-exit-ctrl" /usr/local/bin/vpn-exit-ctrl
install -d -m755 "$VC_STATE"

# switch.env — секрет clash из живого конфига sing-box (root)
CLS="$(python3 -c 'import json;print((json.load(open("/etc/sing-box/config.json")).get("experimental",{}).get("clash_api",{}) or {}).get("secret",""))' 2>/dev/null || true)"
( umask 177; cat > /etc/vpncascade/switch.env <<EOF
CLASH_SECRET=$CLS
MON_FILE=/var/lib/vpncascade/mon.json
DASHBOARD_PATH=/usr/local/share/vpncascade/dashboard.html
EOF
)

install -m644 "$VC_TPL/systemd/vc-mon.service" /etc/systemd/system/vc-mon.service
install -m644 "$VC_TPL/systemd/vc-mon.timer" /etc/systemd/system/vc-mon.timer
install -m644 "$VC_TPL/systemd/vpn-exit-ctrl.service" /etc/systemd/system/vpn-exit-ctrl.service
systemctl daemon-reload
systemctl enable --now vc-mon.timer >/dev/null 2>&1 || true
/usr/local/bin/vc-mon || warn "первый прогон vc-mon завершился с ошибкой (соберётся по таймеру)"
systemctl enable --now vpn-exit-ctrl.service >/dev/null 2>&1 || true
sleep 1
ok "backend: vpn-exit-ctrl=$(systemctl is-active vpn-exit-ctrl) · vc-mon.timer=$(systemctl is-active vc-mon.timer)"

PAGE=/etc/nginx/sites-available/vpncascade-page
if [ -f "$PAGE" ] && need_cmd nginx; then
  TOKEN="$(rand_hex 16)"
  DPASS="$(rand_word 18)"
  printf 'admin:%s\n' "$(openssl passwd -apr1 "$DPASS")" > /etc/nginx/.htpasswd-vpncascade
  chmod 644 /etc/nginx/.htpasswd-vpncascade
  cp "$PAGE" "$VC_STATE/backups/vpncascade-page.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  VC_TOKEN="$TOKEN" python3 - "$PAGE" <<'PY'
import os, re, sys
f = sys.argv[1]; tok = os.environ["VC_TOKEN"]
s = open(f).read()
if "/vpncascade-dash/" in s or f"/s/{tok}/" in s:
    print("already present"); sys.exit(0)
loc = ('''
    location ^~ /s/%s/ {
        auth_basic "vpncascade";
        auth_basic_user_file /etc/nginx/.htpasswd-vpncascade;
        add_header X-Robots-Tag "noindex,nofollow,noarchive" always;
        proxy_pass http://127.0.0.1:8465/;
        proxy_set_header Host $host;
    }
''' % tok)
m = re.search(r'ssl_certificate_key[^\n]+\n', s)
if not m:
    print("ERR: нет якоря ssl_certificate_key"); sys.exit(1)
open(f, "w").write(s[:m.end()] + loc + s[m.end():])
print("location inserted")
PY
  if nginx -t 2>/dev/null; then
    systemctl reload nginx
    BASE="$(state_get base_domain)"; [ -n "$BASE" ] || BASE="<домен>"
    URL="https://${BASE}/s/${TOKEN}/"
    state_set dashboard_url "$URL"; state_set dashboard_user admin; state_set dashboard_pass "$DPASS"
    ok "дашборд: $URL  (логин admin / пароль $DPASS)"
  else
    err "nginx -t не прошёл — откатываю page-vhost"
    last="$(ls -t "$VC_STATE"/backups/vpncascade-page.* 2>/dev/null | head -1)"
    [ -n "$last" ] && cp "$last" "$PAGE"
    warn "дашборд доступен локально: http://127.0.0.1:8465/ (через SSH-туннель)"
  fi
else
  warn "reality-режим (без nginx): дашборд только на 127.0.0.1:8465"
  warn "доступ с ноутбука:  ssh -N -L 8465:127.0.0.1:8465 root@<этот-сервер>  → открой http://127.0.0.1:8465/"
  state_set dashboard_url "http://127.0.0.1:8465/ (SSH-туннель)"
fi
