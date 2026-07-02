#!/usr/bin/env bash
# vpncascade — установка Telegram-бота. Вызов: install.sh <msk|nl>. От root.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
require_root
ROLE="${1:-msk}"
title "Telegram-бот управления ($ROLE)"

BOT_TOKEN="$(ask_secret 'Токен бота от @BotFather (пусто = пропустить установку бота)')"
if [ -z "$BOT_TOKEN" ]; then warn "токен не задан — бот не ставится"; exit 0; fi
CHAT_ID="$(ask_req 'Твой numeric chat_id (узнать: @userinfobot)')"

id vpncascade-bot >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin vpncascade-bot
install -d -o vpncascade-bot -g vpncascade-bot -m750 /opt/vpncascade-bot

log "python venv + зависимости (PTB 21, pyotp, segno)…"
apt_install python3-venv python3-pip
python3 -m venv /opt/vpncascade-bot/venv
/opt/vpncascade-bot/venv/bin/pip install -q --upgrade pip >/dev/null
/opt/vpncascade-bot/venv/bin/pip install -q "python-telegram-bot[socks,job-queue]==21.*" tomli pyotp segno >/dev/null

install -o vpncascade-bot -g vpncascade-bot -m640 "$HERE/tgbot.py" /opt/vpncascade-bot/tgbot.py
install -m755 "$HERE/vpncascade-admin" /usr/local/bin/vpncascade-admin
install -m440 "$HERE/sudoers-vpncascade-bot" /etc/sudoers.d/vpncascade-bot
visudo -cf /etc/sudoers.d/vpncascade-bot >/dev/null

# 2FA
TOTP=""
if confirm "Включить 2FA (TOTP) для мутаций (add-user, переключение выхода, ноги)?" Y; then
  TOTP="$(/opt/vpncascade-bot/venv/bin/python -c 'import pyotp;print(pyotp.random_base32())')"
  URI="otpauth://totp/vpncascade:${ROLE}?secret=${TOTP}&issuer=vpncascade"
  title "2FA — добавь в Google Authenticator / 1Password"
  printf 'Секрет: %s\n' "$TOTP" >&2
  /opt/vpncascade-bot/venv/bin/python -c "import segno,sys;segno.make(sys.argv[1]).terminal(compact=True)" "$URI" >&2 2>/dev/null || printf 'URI: %s\n' "$URI" >&2
  pause_tty
fi

# clash secret (msk) — из живого конфига sing-box
CLASH_SECRET=""
[ "$ROLE" = msk ] && CLASH_SECRET="$(python3 -c 'import json;print((json.load(open("/etc/sing-box/config.json")).get("experimental",{}).get("clash_api",{}) or {}).get("secret",""))' 2>/dev/null || true)"

PROXY_LINE="# proxy не нужен (Telegram доступен напрямую)"
[ "$ROLE" = msk ] && PROXY_LINE='proxy = "socks5h://127.0.0.1:1081"   # Москва ходит в Telegram через каскад'
TOTP_LINE="# totp_secret не задан (мутации открыты)"
[ -n "$TOTP" ] && TOTP_LINE="totp_secret = \"$TOTP\""
CLASH_LINE="# clash_secret не задан"
[ -n "$CLASH_SECRET" ] && CLASH_LINE="clash_secret = \"$CLASH_SECRET\""

umask 177
sed -e "s|{{TOKEN}}|$BOT_TOKEN|" -e "s|{{CHAT_ID}}|$CHAT_ID|" -e "s|{{LABEL}}|$ROLE|" \
    -e "s|{{PROXY_LINE}}|$PROXY_LINE|" -e "s|{{TOTP_LINE}}|$TOTP_LINE|" -e "s|{{CLASH_LINE}}|$CLASH_LINE|" \
    "$HERE/config.tmpl.toml" > /opt/vpncascade-bot/config.toml
chown vpncascade-bot:vpncascade-bot /opt/vpncascade-bot/config.toml
chmod 600 /opt/vpncascade-bot/config.toml
umask 022

install -m644 "$VC_TPL/systemd/vpncascade-bot.service" /etc/systemd/system/vpncascade-bot.service
if [ "$ROLE" = msk ]; then
  install -d /etc/systemd/system/vpncascade-bot.service.d
  cat > /etc/systemd/system/vpncascade-bot.service.d/egress.conf <<'EOF'
[Service]
IPAddressDeny=any
IPAddressAllow=localhost
EOF
fi
systemctl daemon-reload
systemctl enable --now vpncascade-bot >/dev/null 2>&1 || true
sleep 2
ok "бот: $(systemctl is-active vpncascade-bot). Напиши ему /start в Telegram."
[ "$(systemctl is-active vpncascade-bot)" = active ] || warn "бот не active — журнал: journalctl -u vpncascade-bot -n 30"
