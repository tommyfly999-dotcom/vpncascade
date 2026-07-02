#!/usr/bin/env bash
# vpncascade — роль ЗАРУБЕЖНЫЙ ВЫХОД. Ставится ПЕРВЫМ, печатает join-бандл для Москвы.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/common.sh"
. "$HERE/harden.sh"; . "$HERE/certbot.sh"; . "$HERE/mieru.sh"; . "$HERE/exitlock.sh"

require_root
state_init
os_detect
title "vpncascade — ЗАРУБЕЖНЫЙ СЕРВЕР ВЫХОДА"
printf 'Этот сервер будет отдавать трафик в интернет. Ставь его ПЕРВЫМ.\nОС: %s  Арх: %s\n\n' "${OS_PRETTY:-?}" "$ARCH_DEB" >&2

# --- Вопросы ------------------------------------------------------------------
MODE=reality; SNI=""; EMAIL=""; CAMOUFLAGE="www.microsoft.com"; LEGS=""
if confirm "Есть домен/поддомен с A-записью на IP этого сервера? (нужен для TLS-ног ws/hy2/naive/grpc)" N; then
  MODE=domain
  SNI="$(ask_req 'Имя ноды (A-запись уже указывает сюда), напр. exit1.example.com')"
  EMAIL="$(ask_req 'Email для Let'\''s Encrypt')"
  LEGS="$(ask 'Ноги прыжка (через запятую)' 'ws,hy2,naive,grpc')"
else
  MODE=reality
  CAMOUFLAGE="$(ask 'SNI-камуфляж Reality (крупный чужой сайт на :443)' 'www.microsoft.com')"
  SNI="$CAMOUFLAGE"
  LEGS="reality"
  warn "без домена доступна только Reality-нога (naive/ws/hy2 требуют валидный серт)"
fi
confirm "Добавить ногу Mieru (доп. класс обфускации, отдельный демон)?" Y && LEGS="${LEGS},mieru"

EXIT_IP="$(public_ip)"
EXIT_IP="$(ask 'Публичный IPv4 этого сервера' "$EXIT_IP")"
is_ipv4 "$EXIT_IP" || die "нужен корректный IPv4"
LABEL="$(ask 'Метка выхода (для дашборда)' 'exit1')"
SSH_PORT="$(ask 'SSH-порт этого сервера (для правила ufw; порт НЕ меняем)' '22')"
MSK_IP="$(ask 'Знаешь публичный IP сервера Москвы? (для firewall-лока; Enter — залочить позже)' '')"

# --- Установка ----------------------------------------------------------------
harden_base "$SSH_PORT" Y
install_singbox

log "генерирую секреты ног…"
install -d -m700 "$VC_ETC"
SECR="$VC_ETC/exit-secrets.json"
python3 "$VC_PY/gensecrets.py" exit --mode "$MODE" --legs "$LEGS" --sni "$SNI" --exit-ip "$EXIT_IP" --label "$LABEL" > "$SECR"
chmod 600 "$SECR"
ok "секреты сгенерированы (в $SECR, режим $MODE, ноги: $LEGS)"

if [ "$MODE" = domain ]; then
  certbot_issue "$EMAIL" "$SNI"
fi

CAND="$(mktemp)"
python3 "$VC_PY/build_exit_config.py" --secrets "$SECR" --cert-dir /etc/sing-box --out "$CAND"
apply_singbox "$CAND" || die "конфиг выхода не применился"
rm -f "$CAND"

# Mieru-нога (отдельный демон)
if printf '%s' "$LEGS" | grep -q mieru; then
  m_user="$(secret_leg_field "$SECR" mieru user)"; m_pass="$(secret_leg_field "$SECR" mieru password)"
  mita_exit_setup "$m_user" "$m_pass" 8447
fi

# --- Firewall-лок ног ---------------------------------------------------------
title "Firewall (доступ к ногам только для Москвы)"
if [ -n "$MSK_IP" ]; then
  exit_lock_to "$MSK_IP" "$SECR"
else
  exit_open_world "$SECR"
fi

# --- Состояние + CLI + бандл --------------------------------------------------
state_set role exit
state_set mode "$MODE"
state_set label "$LABEL"
state_set exit_ip "$EXIT_IP"
state_set legs "$LEGS"
vc_install_runtime

BUNDLE="$VC_ETC/bundle.txt"
python3 "$VC_PY/bundle.py" encode --in "$SECR" > "$BUNDLE"
chmod 600 "$BUNDLE"

title "ГОТОВО — выход поднят"
cat >&2 <<EOF
Дальше: скопируй ЭТОТ бандл и вставь при установке Москвы.
⚠️  Бандл содержит СЕКРЕТЫ ног — передавай приватно (не в открытый чат), потом сотри.

EOF
cat "$BUNDLE"
cat >&2 <<EOF

Полезное:
  vpncascade show-bundle     — снова показать бандл
  vpncascade lock-msk <IP>   — залочить ноги на egress-IP Москвы (обязательно, если пропустил)
  vpncascade status          — состояние выхода
EOF
if [ -f "$VC_ETC/pending-lock" ]; then
  warn "НЕ ЗАБУДЬ: порты ног пока открыты миру. После Москвы выполни здесь: vpncascade lock-msk <EGRESS_IP>"
fi
