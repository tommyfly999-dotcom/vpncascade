#!/usr/bin/env bash
# vpncascade — установка Mac-клиента (split-tunnel: РФ напрямую, заблокированное через каскад).
# Вход — client-бандл, который печатает Москва:  vpncascade client-bundle <имя>
# Ставит ~/vpncascade: бинари (sing-box/naive/mieru) + конфиги + vpn-up/down/status/lock/unlock/panic.
# Маршрутизация по geoip страны назначения, НЕ по .ru TLD (урок patch 2026-06-16).
set -euo pipefail
DIR="$HOME/vpncascade"
MIERU_VER="3.34.0"      # совпадает с mita на сервере

say(){ printf '\033[36m•\033[0m %s\n' "$*"; }
ok(){ printf '\033[32m✓\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m!\033[0m %s\n' "$*"; }
die(){ printf '\033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || die "этот установщик для macOS"
command -v python3 >/dev/null || die "нужен python3 (xcode-select --install)"

# --- 1. Читаем client-бандл -------------------------------------------------
BUNDLE_RAW=""
if [ $# -ge 1 ] && [ -f "$1" ]; then
  BUNDLE_RAW="$(cat "$1")"
else
  echo "Вставь client-бандл (строки BEGIN/END), затем Ctrl-D:"
  BUNDLE_RAW="$(cat)"
fi
BJSON="$(printf '%s' "$BUNDLE_RAW" | python3 -c '
import sys,base64,json
lines=[]; inside=False
for ln in sys.stdin.read().splitlines():
    s=ln.strip()
    if s=="-----BEGIN VPNCASCADE CLIENT-----": inside=True; continue
    if s=="-----END VPNCASCADE CLIENT-----": break
    if inside: lines.append(s)
blob="".join(lines)
try: print(json.dumps(json.loads(base64.b64decode(blob))))
except Exception as e: sys.stderr.write("bad bundle: %s\n"%e); sys.exit(1)
')" || die "бандл не разобран"

get(){ printf '%s' "$BJSON" | python3 -c "import json,sys;d=json.load(sys.stdin);print(d$1)" 2>/dev/null || true; }
HAS_NAIVE="$(get '.get(\"naive\") is not None')"
HAS_MIERU="$(get '.get(\"mieru\") is not None')"
NAIVE_HOST="$(get '[\"naive\"][\"host\"]' )"; NAIVE_USER="$(get '[\"naive\"][\"user\"]')"; NAIVE_PASS="$(get '[\"naive\"][\"pass\"]')"
MIERU_IP="$(get '[\"mieru\"][\"host_ip\"]')"; MIERU_PORT="$(get '[\"mieru\"][\"port\"]')"; MIERU_USER="$(get '[\"mieru\"][\"user\"]')"; MIERU_PASS="$(get '[\"mieru\"][\"pass\"]')"
KS_IPS="$(printf '%s' "$BJSON" | python3 -c 'import json,sys;print(" ".join(json.load(sys.stdin).get("killswitch_ips",[])))')"
[ "$HAS_NAIVE" = True ] || [ "$HAS_MIERU" = True ] || die "в бандле нет входов naive/mieru"

case "$(uname -m)" in arm64) SB_A=arm64; NV_A=arm64; MI_A=arm64;; *) SB_A=amd64; NV_A=x64; MI_A=amd64;; esac
mkdir -p "$DIR"; cd "$DIR"

# --- 2. Бинари --------------------------------------------------------------
latest_tag(){ curl -fsSL "https://api.github.com/repos/$1/releases/latest" 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["tag_name"])' 2>/dev/null || true; }
dl(){ curl -fL --retry 3 -o "$1" "$2"; }

if [ "$HAS_NAIVE" = True ] && [ ! -x "$DIR/naive" ]; then
  T="$(latest_tag klzgrad/naiveproxy)"; V="${T#v}"
  say "naive $T ($NV_A)…"
  if [ -n "$V" ] && dl nv.txz "https://github.com/klzgrad/naiveproxy/releases/download/${T}/naiveproxy-${V}-mac-${NV_A}.tar.xz"; then
    tar xf nv.txz; find . -name naive -type f -maxdepth 2 -exec mv {} "$DIR/naive" \; ; rm -rf nv.txz naiveproxy-* ; chmod +x naive && ok "naive"
  else warn "naive не скачался — положи бинарь в $DIR/naive вручную"; fi
fi
if [ "$HAS_MIERU" = True ] && [ ! -x "$DIR/mieru" ]; then
  say "mieru $MIERU_VER ($MI_A)…"
  if dl mi.tgz "https://github.com/enfein/mieru/releases/download/v${MIERU_VER}/mieru_${MIERU_VER}_darwin_${MI_A}.tar.gz"; then
    tar xf mi.tgz; [ -f mieru ] && chmod +x mieru && ok "mieru"; rm -f mi.tgz
  else warn "mieru не скачался — положи бинарь в $DIR/mieru вручную"; fi
fi
if [ ! -x "$DIR/sing-box" ]; then
  T="$(latest_tag SagerNet/sing-box)"; V="${T#v}"
  say "sing-box $T ($SB_A)…"
  if [ -n "$V" ] && dl sb.tgz "https://github.com/SagerNet/sing-box/releases/download/${T}/sing-box-${V}-darwin-${SB_A}.tar.gz"; then
    tar xf sb.tgz; find . -name sing-box -type f -maxdepth 2 -exec mv {} "$DIR/sing-box" \; ; rm -rf sb.tgz sing-box-*/ ; chmod +x sing-box && ok "sing-box"
  else die "sing-box не скачался — без него туннель не поднять"; fi
fi
xattr -dr com.apple.quarantine "$DIR"/naive "$DIR"/mieru "$DIR"/sing-box 2>/dev/null || true

say "список РФ-подсетей (ru.zone)…"
curl -fsSL https://www.ipdeny.com/ipblocks/data/countries/ru.zone -o "$DIR/ru.zone" || warn "ru.zone не скачался (нужен для киллсвича)"

# --- 3. Конфиги -------------------------------------------------------------
if [ "$HAS_NAIVE" = True ]; then
cat > "$DIR/naive.json" <<EOF
{ "listen": "socks://127.0.0.1:1080",
  "proxy": "https://${NAIVE_USER}:${NAIVE_PASS}@${NAIVE_HOST}:443",
  "padding": true }
EOF
fi
if [ "$HAS_MIERU" = True ]; then
cat > "$DIR/mieru-mac.json" <<EOF
{ "profiles": [ { "profileName": "msk",
      "user": { "name": "${MIERU_USER}", "password": "${MIERU_PASS}" },
      "servers": [ { "ipAddress": "${MIERU_IP}", "portBindings": [{ "port": ${MIERU_PORT}, "protocol": "TCP" }] } ],
      "mtu": 1400, "multiplexing": { "level": "MULTIPLEXING_HIGH" } } ],
  "activeProfile": "msk", "rpcPort": 8964, "socks5Port": 1081, "loggingLevel": "INFO" }
EOF
  HOME="$DIR" "$DIR/mieru" apply config "$DIR/mieru-mac.json" >/dev/null 2>&1 || true
fi

# tun.json генерируем для нужного бэкенда (socks-порт как аргумент)
_write_tun(){ # _write_tun <file> <socks_port>
cat > "$1" <<EOF
{ "log": { "level": "warn" },
  "dns": { "servers": [
      { "type": "tls", "tag": "proxy-dns", "server": "1.1.1.1", "detour": "proxy-out" },
      { "type": "udp", "tag": "direct-dns", "server": "77.88.8.8" } ],
    "rules": [ { "domain_suffix": [".ru", ".su", ".xn--p1ai"], "server": "direct-dns" } ],
    "final": "proxy-dns", "strategy": "ipv4_only" },
  "inbounds": [ { "type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"],
      "auto_route": true, "strict_route": true, "stack": "gvisor" } ],
  "outbounds": [ { "type": "socks", "tag": "proxy-out", "server": "127.0.0.1", "server_port": $2, "version": "5" },
      { "type": "direct", "tag": "direct" } ],
  "route": { "rules": [
      { "action": "sniff" },
      { "protocol": "dns", "action": "hijack-dns" },
      { "ip_is_private": true, "outbound": "direct" },
      { "ip_cidr": ["77.88.8.8/32"], "outbound": "direct" },
      { "rule_set": "geoip-ru", "outbound": "direct" } ],
    "rule_set": [ { "type": "remote", "tag": "geoip-ru", "format": "binary",
        "url": "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-ru.srs",
        "download_detour": "proxy-out" } ],
    "final": "proxy-out", "auto_detect_interface": true,
    "default_domain_resolver": { "server": "proxy-dns" } } }
EOF
}
[ "$HAS_NAIVE" = True ] && _write_tun "$DIR/tun.json" 1080
[ "$HAS_MIERU" = True ] && _write_tun "$DIR/tun-mieru.json" 1081

# --- 4. Скрипты vpn-* -------------------------------------------------------
cat > "$DIR/vpn-up" <<'EOF'
#!/bin/bash
# Включить VPN. Без аргумента — naive; "vpn-up mieru" — через mieru. Оба ведут в каскад.
DIR="$HOME/vpncascade"; cd "$DIR" || exit 1
BACKEND="${1:-naive}"
if pgrep -x sing-box >/dev/null; then echo "✅ VPN уже включён. Смена входа: vpn-down, потом vpn-up [naive|mieru]."; exit 0; fi
case "$BACKEND" in
  naive)
    [ -x ./naive ] || { echo "❌ нет бинаря naive"; exit 1; }
    TUN_CFG="tun.json"
    pgrep -f 'naive.*naive.json' >/dev/null || { nohup ./naive naive.json >naive.log 2>&1 & sleep 1; }
    pgrep -f 'naive.*naive.json' >/dev/null && echo "naive: ОК (socks 1080)" || { echo "❌ naive не стартовал"; tail -5 naive.log; exit 1; }
    ;;
  mieru)
    [ -x ./mieru ] || { echo "❌ нет бинаря mieru"; exit 1; }
    TUN_CFG="tun-mieru.json"
    HOME="$DIR" ./mieru status 2>/dev/null | grep -qi 'is running' || { HOME="$DIR" ./mieru start >/dev/null 2>&1; sleep 2; }
    HOME="$DIR" ./mieru status 2>/dev/null | grep -qi 'is running' && echo "mieru: ОК (socks 1081)" || { echo "❌ mieru не стартовал"; exit 1; }
    ;;
  *) echo "неизвестный бэкенд: $BACKEND (naive|mieru)"; exit 1;;
esac
echo "Поднимаю туннель ($BACKEND) — введи пароль Mac:"
sudo -v || { echo "❌ пароль не принят"; exit 1; }
sudo nohup ./sing-box run -c "$TUN_CFG" >singbox.log 2>&1 &
for i in $(seq 1 8); do pgrep -x sing-box >/dev/null && break; sleep 1; done
if pgrep -x sing-box >/dev/null; then sleep 1; echo "✅ VPN ВКЛ ($BACKEND). Проверить: vpn-status · Выключить: vpn-down"; else echo "❌ TUN не поднялся:"; tail -8 singbox.log; fi
EOF

cat > "$DIR/vpn-down" <<'EOF'
#!/bin/bash
DIR="$HOME/vpncascade"
echo "Выключаю VPN…"
sudo pfctl -d 2>/dev/null
sudo pkill -TERM -x sing-box 2>/dev/null; sleep 1
pkill -TERM -f 'naive.*naive.json' 2>/dev/null
HOME="$DIR" "$DIR/mieru" stop >/dev/null 2>&1
sleep 1
pgrep -x sing-box >/dev/null && { echo "добиваю…"; sudo pkill -9 -x sing-box; }
echo "✅ VPN ВЫКЛ."
EOF

cat > "$DIR/vpn-status" <<'EOF'
#!/bin/bash
DIR="$HOME/vpncascade"
echo "──── VPN ────"
pgrep -f 'naive.*naive.json' >/dev/null && echo "naive: ✅" || echo "naive: ❌"
HOME="$DIR" "$DIR/mieru" status 2>/dev/null | grep -qi 'is running' && echo "mieru: ✅" || echo "mieru: ❌"
if pgrep -x sing-box >/dev/null; then echo "туннель: ✅"; TUN=1; else echo "туннель: ❌"; TUN=0; fi
TR=$(curl -s --max-time 12 https://1.1.1.1/cdn-cgi/trace 2>/dev/null)
IP=$(echo "$TR"|grep '^ip='|cut -d= -f2); LOC=$(echo "$TR"|grep '^loc='|cut -d= -f2)
echo "выход: ${IP:-нет ответа} ${LOC:+($LOC)}"
if [ "$TUN" = 1 ]; then
  if [ -n "$IP" ] && [ "$LOC" != RU ]; then echo "✅ забугор через выход ($LOC), утечки нет";
  elif [ -z "$IP" ]; then echo "⚠️ нет ответа — перезапусти vpn-down/vpn-up";
  else echo "❗️выход RU при туннеле — возможна утечка, vpn-down→vpn-up"; fi
else echo "ℹ️ VPN выключен — прямой доступ ($LOC)"; fi
EOF

# vpn-lock (киллсвич): пропускаем вход Москвы, РФ-подсети, локалку, Яндекс-DNS, DHCP
KS_PASS=""
for ip in $KS_IPS; do KS_PASS="${KS_PASS}pass out quick on { \$PHYS } to ${ip}
"; done
cat > "$DIR/vpn-lock" <<EOF
#!/bin/bash
DIR="\$HOME/vpncascade"; cd "\$DIR" || exit 1
[ -s ru.zone ] || { echo "❌ нет ru.zone"; exit 1; }
PHYS=""
for i in \$(ifconfig -lu); do case "\$i" in en*) ifconfig "\$i" 2>/dev/null | grep -q 'inet ' && PHYS="\$PHYS \$i";; esac; done
PHYS="\$(echo \$PHYS | xargs)"; [ -n "\$PHYS" ] || { echo "❌ нет активного интерфейса"; exit 1; }
cat > killswitch.pf <<PF
table <ru> persist file "\$DIR/ru.zone"
table <priv> const { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }
set skip on lo0
block drop out on { \$PHYS }
pass out quick on { \$PHYS } to <priv>
pass out quick on { \$PHYS } to <ru>
${KS_PASS}pass out quick on { \$PHYS } to 77.88.8.8
pass out quick on { \$PHYS } proto udp to port { 67, 68 }
PF
if sudo pfctl -nf killswitch.pf 2>/tmp/vpn-pf.err; then sudo pfctl -f killswitch.pf >/dev/null 2>&1; sudo pfctl -e >/dev/null 2>&1; echo "🔒 киллсвич ВКЛ"; else echo "❌ правила pf не прошли:"; cat /tmp/vpn-pf.err; exit 1; fi
EOF

cat > "$DIR/vpn-unlock" <<'EOF'
#!/bin/bash
sudo pfctl -d >/dev/null 2>&1; echo "🔓 киллсвич ВЫКЛ"
EOF

cat > "$DIR/vpn-panic" <<'EOF'
#!/bin/bash
DIR="$HOME/vpncascade"
sudo pfctl -d 2>/dev/null; sudo pkill -x sing-box 2>/dev/null
pkill -f 'naive.*naive.json' 2>/dev/null; HOME="$DIR" "$DIR/mieru" stop >/dev/null 2>&1
echo "✅ сброшено (pf off, туннель остановлен). Странный интернет — перезагрузи Mac."
EOF

chmod +x "$DIR"/vpn-up "$DIR"/vpn-down "$DIR"/vpn-status "$DIR"/vpn-lock "$DIR"/vpn-unlock "$DIR"/vpn-panic
case ":$PATH:" in *":$DIR:"*) :;; *) echo "export PATH=\"$DIR:\$PATH\"" >> "$HOME/.zshrc"; warn "добавил $DIR в PATH (.zshrc) — открой новый терминал";; esac

ok "Готово. Команды: vpn-up · vpn-up mieru · vpn-status · vpn-down · vpn-lock · vpn-unlock · vpn-panic"
echo "Первый запуск: vpn-up  (спросит пароль Mac для туннеля), затем vpn-status"
