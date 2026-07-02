#!/usr/bin/env bash
# vpncascade — выпуск сертификата Let's Encrypt (standalone) + deploy-hook для sing-box.
# Серт кладётся в /etc/sing-box/<primary>.{crt,key} (sing-box читает надёжнее из своего каталога).
# Naive НЕ умеет tls.insecure → нужен валидный серт (урок patch 2026-06-26).

# certbot_issue <email> <domain1> [<domain2> ...]
#   primary = domain1 → имя файлов и каталога live/. Возвращает cert_base = domain1 (в CERT_BASE).
certbot_issue() {
  local email="$1"; shift
  local primary="$1"
  [ -n "$primary" ] || die "certbot_issue: не задан домен"
  apt_install certbot
  local dargs=() d
  for d in "$@"; do dargs+=(-d "$d"); done

  # порт 80 для http-01 — временно
  local reopen80=0
  ufw status 2>/dev/null | grep -q '80/tcp' || { ufw_allow 80/tcp; reopen80=1; }
  log "certbot: выпускаю серт для: $* (email $email)"
  if certbot certonly --standalone --preferred-challenges http --non-interactive \
       --agree-tos -m "$email" --no-eff-email "${dargs[@]}"; then
    _certbot_deploy_hook
    _certbot_copy "$primary"
    ok "серт получен: /etc/sing-box/$primary.{crt,key} (cert-base = $primary)"
  else
    [ "$reopen80" = 1 ] && { ufw delete allow 80/tcp >/dev/null 2>&1 || true; }
    die "certbot не выпустил серт. Проверь: A-запись $primary → этот сервер; порт 80 открыт; домен резолвится."
  fi
  [ "$reopen80" = 1 ] && { ufw delete allow 80/tcp >/dev/null 2>&1 || true; }
}

_certbot_copy() {  # копия live/<h> → /etc/sing-box/<h>.{crt,key}
  local h="$1"
  install -d -m755 /etc/sing-box
  cp "/etc/letsencrypt/live/$h/fullchain.pem" "/etc/sing-box/$h.crt"
  cp "/etc/letsencrypt/live/$h/privkey.pem"   "/etc/sing-box/$h.key"
  chown root:sing-box "/etc/sing-box/$h.key" 2>/dev/null || true
  chmod 640 "/etc/sing-box/$h.key" 2>/dev/null || true
  chmod 644 "/etc/sing-box/$h.crt" 2>/dev/null || true
}

_certbot_deploy_hook() {  # авто-обновление копий при renew + рестарт sing-box
  install -d -m755 /etc/letsencrypt/renewal-hooks/deploy
  cat > /etc/letsencrypt/renewal-hooks/deploy/vpncascade-singbox.sh <<'EOF'
#!/bin/bash
# vpncascade: после renew обновляем копии сертов для sing-box и перезапускаем службу.
for h in $(ls /etc/letsencrypt/live 2>/dev/null); do
  [ -f "/etc/letsencrypt/live/$h/fullchain.pem" ] || continue
  cp "/etc/letsencrypt/live/$h/fullchain.pem" "/etc/sing-box/$h.crt" 2>/dev/null || true
  cp "/etc/letsencrypt/live/$h/privkey.pem"   "/etc/sing-box/$h.key" 2>/dev/null || true
  chown root:sing-box "/etc/sing-box/$h.key" 2>/dev/null || true
  chmod 640 "/etc/sing-box/$h.key" 2>/dev/null || true
done
systemctl restart sing-box 2>/dev/null || true
EOF
  chmod +x /etc/letsencrypt/renewal-hooks/deploy/vpncascade-singbox.sh
}
