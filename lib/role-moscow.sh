#!/usr/bin/env bash
# vpncascade — роль МОСКВА (вход каскада). Ставится ПОСЛЕ выходов (нужны их join-бандлы).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/common.sh"
. "$HERE/harden.sh"; . "$HERE/certbot.sh"; . "$HERE/mieru.sh"; . "$HERE/nginx-sni.sh"

require_root
state_init
os_detect
title "vpncascade — СЕРВЕР ВХОДА «МОСКВА»"
printf 'К этому серверу подключаются клиенты; он перебрасывает трафик на выходы.\nОС: %s  Арх: %s\n' "${OS_PRETTY:-?}" "$ARCH_DEB" >&2

# --- 1. Бандлы выходов --------------------------------------------------------
title "Выходы каскада (join-бандлы)"
install -d -m700 "$VC_ETC/bundles"
SLOT=0
while :; do
  bfile="$VC_ETC/bundles/slot${SLOT}.raw"
  if ! read_bundle_to "$bfile"; then warn "бандл без END-маркера, попробуй снова"; continue; fi
  if python3 "$VC_PY/bundle.py" decode --in "$bfile" > "$VC_ETC/bundles/slot${SLOT}.json" 2>"$VC_ETC/bundles/err"; then
    lbl="$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d.get("label"),d.get("mode"),d.get("exit_ip"))' "$VC_ETC/bundles/slot${SLOT}.json")"
    ok "выход #$((SLOT+1)) принят: $lbl"
    SLOT=$((SLOT+1))
  else
    err "бандл не принят:"; sed 's/^/    /' "$VC_ETC/bundles/err" >&2
    confirm "повторить ввод этого бандла?" Y && continue
  fi
  confirm "Добавить ещё один выход?" N || break
done
[ "$SLOT" -ge 1 ] || die "нужен хотя бы один выход"
python3 - "$VC_ETC"/bundles/slot*.json > "$VC_ETC/bundles.json" <<'PY'
import json,sys
print(json.dumps([json.load(open(f)) for f in sys.argv[1:]]))
PY
ok "выходов принято: $SLOT"

# --- 2. Домен/режим входов ----------------------------------------------------
title "Клиентские входы"
MODE=reality; BASE=""; NAIVE_SNI=""; WWW_SNI=""; EMAIL=""; CAMOUFLAGE="www.microsoft.com"; INPUTS="reality"; CERT_BASE=""
if confirm "Есть домен для клиентских входов? (полный набор Naive/WS/Hy2/gRPC/Reality)" Y; then
  MODE=domain
  BASE="$(ask_req 'Базовый домен (клиенты видят обычный сайт), напр. example.com')"
  NAIVE_SNI="$(ask 'Секретный поддомен для Naive/Hysteria2' "dl.${BASE}")"
  WWW_SNI="$(ask 'SNI для www/Reality/gRPC' "www.${BASE}")"
  EMAIL="$(ask_req 'Email для Let'\''s Encrypt')"
  INPUTS="$(ask 'Какие входы включить (через запятую)' 'naive,ws,grpc,reality,hy2')"
else
  MODE=reality
  CAMOUFLAGE="$(ask 'SNI-камуфляж Reality' 'www.microsoft.com')"
  INPUTS="reality"
  warn "без домена клиентам доступен только Reality-вход"
fi
MIERU_INPUT=0
confirm "Добавить Mieru-ВХОД для клиентов (терминальный клиент)?" N && { MIERU_INPUT=1; INPUTS="${INPUTS},mieru"; }

ENTRY_IP="$(public_ip)"
ENTRY_IP="$(ask 'Публичный IPv4 Москвы (для Hysteria2/Reality/gRPC direct)' "$ENTRY_IP")"
is_ipv4 "$ENTRY_IP" || die "нужен корректный IPv4"
FIRST_USER="$(ask 'Имя первого VPN-пользователя' 'ed')"
SSH_PORT="$(ask 'SSH-порт этого сервера (для ufw; порт НЕ меняем)' '22')"

# опциональные модули (ставятся в конце)
WANT_DASH=0; WANT_BOT=0
confirm "Поставить дашборд-монитор + переключатель выхода на этой Москве?" Y && WANT_DASH=1
confirm "Поставить Telegram-бота управления?" N && WANT_BOT=1

# --- 3. Установка каскада -----------------------------------------------------
harden_base "$SSH_PORT" N
install_singbox
# входные порты в ufw
ufw_allow 443/tcp; ufw_allow 443/udp
[ "$MIERU_INPUT" = 1 ] && ufw_allow 2087/tcp

log "генерирую общие секреты входов (ws-path, grpc-service, reality-keypair, clash-secret)…"
MI="$VC_ETC/moscow-inputs.json"
python3 "$VC_PY/gensecrets.py" moscow > "$MI"; chmod 600 "$MI"

if [ "$MODE" = domain ]; then
  title "Сертификат Let's Encrypt"
  for h in "$BASE" "$WWW_SNI" "$NAIVE_SNI"; do
    got="$(dig +short "$h" 2>/dev/null | tail -1)"
    [ "$got" = "$ENTRY_IP" ] || warn "DNS: $h → ${got:-нет A-записи} (ожидался $ENTRY_IP). Серт может не выпуститься."
  done
  # dedup доменов
  DOMS="$(printf '%s\n%s\n%s\n' "$BASE" "$WWW_SNI" "$NAIVE_SNI" | awk '!seen[$0]++')"
  # shellcheck disable=SC2086
  certbot_issue "$EMAIL" $DOMS
  CERT_BASE="$BASE"
fi

CAND="$(mktemp)"
python3 "$VC_PY/build_moscow_config.py" --bundles "$VC_ETC/bundles.json" --moscow-inputs "$MI" \
  --mode "$MODE" --inputs "$INPUTS" --entry-ip "$ENTRY_IP" \
  --base-domain "$BASE" --naive-sni "$NAIVE_SNI" --www-sni "$WWW_SNI" --cert-base "$CERT_BASE" \
  --camouflage "$CAMOUFLAGE" --cert-dir /etc/sing-box --out "$CAND"
apply_singbox "$CAND" || die "конфиг Москвы не применился"
rm -f "$CAND"

# --- 4. nginx (domain) --------------------------------------------------------
if [ "$MODE" = domain ]; then
  export NGX_ENTRY_IP="$ENTRY_IP" NGX_BASE="$BASE" NGX_WWW_SNI="$WWW_SNI" NGX_NAIVE_SNI="$NAIVE_SNI" NGX_CERT_BASE="$CERT_BASE"
  export NGX_WS_PATH="$(python3 -c 'import json;print(json.load(open("'"$MI"'"))["ws_path"])')"
  export NGX_GRPC_SVC="$(python3 -c 'import json;print(json.load(open("'"$MI"'"))["grpc_service"])')"
  printf '%s' "$INPUTS" | grep -q naive   && export NGX_HAS_NAIVE=1   || export NGX_HAS_NAIVE=0
  printf '%s' "$INPUTS" | grep -q '\bws\b'   && export NGX_HAS_WS=1   || export NGX_HAS_WS=0
  printf '%s' "$INPUTS" | grep -q grpc    && export NGX_HAS_GRPC=1    || export NGX_HAS_GRPC=0
  printf '%s' "$INPUTS" | grep -q reality && export NGX_HAS_REALITY=1 || export NGX_HAS_REALITY=0
  nginx_sni_setup || warn "nginx не поднялся — входы за nginx (naive/ws/grpc) могут не работать"
fi

# --- 5. Mieru: клиенты на выходы + вход ---------------------------------------
i=0
for bf in "$VC_ETC"/bundles/slot*.json; do
  if python3 -c 'import json,sys;sys.exit(0 if "mieru" in json.load(open(sys.argv[1])).get("legs",{}) else 1)' "$bf"; then
    eip="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["exit_ip"])' "$bf")"
    muser="$(secret_leg_field "$bf" mieru user)"; mpass="$(secret_leg_field "$bf" mieru password)"
    mieru_client_setup "$i" "$eip" "$muser" "$mpass" 8447
  fi
  i=$((i+1))
done
if [ "$MIERU_INPUT" = 1 ]; then
  ed_mpass="$(rand_hex 16)"
  mita_moscow_input_setup "edmieru" "$ed_mpass" 2087
  state_set mieru_input_user edmieru
  ( umask 177; printf '{"user":"edmieru","password":"%s","port":2087}\n' "$ed_mpass" > "$VC_ETC/mieru-input.json" )
fi

# --- 6. Canary ----------------------------------------------------------------
title "Проверка каскада (canary)"
moscow_canary() {
  local i ip
  for i in 1 2 3 4 5 6; do
    ip="$(curl -fsS --max-time 8 --socks5-hostname 127.0.0.1:1081 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | sed -n 's/^ip=//p')"
    [ -n "$ip" ] && { ok "каскад выходит как $ip"; return 0; }
    sleep 3
  done
  warn "каскад пока не отвечает через socks 1081 — если ноги ещё не залочены на Москву, сделай lock-msk на выходах и подожди ~1 мин"
  return 1
}
moscow_canary || true

# --- 7. vpnuser + первый пользователь -----------------------------------------
title "Управление пользователями (vpnuser)"
python3 - "$MODE" "$ENTRY_IP" "$BASE" "$NAIVE_SNI" "$WWW_SNI" "$INPUTS" "$MI" "$CAMOUFLAGE" > "$VC_ETC/vpnuser.json" <<'PY'
import json,sys
mode,entry,base,naive_sni,www_sni,inputs,mi_path,camo = sys.argv[1:9]
mi=json.load(open(mi_path))
cfg={
 "mode":mode,"entry_ip":entry,"base_domain":base,"naive_sni":naive_sni,"www_sni":www_sni,
 "camouflage":camo,"ws_path":mi["ws_path"],"grpc_service":mi["grpc_service"],
 "reality_pbk":mi["reality"]["public_key"],"reality_sid":mi["reality"]["short_id"],
 "inputs":[x for x in inputs.split(",") if x and x!="mieru"],
 "sub_dir":"/var/www/holding/sub",
 "sub_urlbase": (f"https://{base}/sub/" if base else ""),
}
print(json.dumps(cfg,ensure_ascii=False,indent=2))
PY
chmod 600 "$VC_ETC/vpnuser.json"
[ -f "$VC_MODULES/vpnuser/install.sh" ] && bash "$VC_MODULES/vpnuser/install.sh" || warn "модуль vpnuser не найден (первый юзер не создан)"
if need_cmd vpnuser; then
  vpnuser add "$FIRST_USER" all || warn "vpnuser add $FIRST_USER не удался"
fi

# --- 8. Опциональные модули ---------------------------------------------------
state_set role moscow
state_set mode "$MODE"
state_set entry_ip "$ENTRY_IP"
[ -n "$BASE" ] && state_set base_domain "$BASE"
vc_install_runtime

[ "$WANT_DASH" = 1 ] && { [ -f "$VC_MODULES/monitor/install.sh" ] && bash "$VC_MODULES/monitor/install.sh" || warn "модуль monitor ещё не собран"; }
[ "$WANT_BOT" = 1 ]  && { [ -f "$VC_MODULES/tgbot/install.sh" ]   && bash "$VC_MODULES/tgbot/install.sh" msk || warn "модуль tgbot ещё не собран"; }

# --- 9. Финальные инструкции --------------------------------------------------
title "ГОТОВО — Москва поднята"
hr
echo "1) ЗАЛОЧЬ ноги на выходах (если ещё не сделал). Egress-IP этой Москвы к каждому выходу:" >&2
for bf in "$VC_ETC"/bundles/slot*.json; do
  eip="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["exit_ip"])' "$bf")"
  egr="$(derive_egress "$eip")"
  printf '   выход %-15s → на нём выполни:  vpncascade lock-msk %s\n' "$eip" "${egr:-$ENTRY_IP}" >&2
done
echo "2) Ссылки первого пользователя:" >&2
need_cmd vpnuser && vpnuser link "$FIRST_USER" >&2 2>/dev/null || true
echo "   combined-sub + QR:  vpncascade sub $FIRST_USER" >&2
echo "3) Управление: vpncascade help" >&2
