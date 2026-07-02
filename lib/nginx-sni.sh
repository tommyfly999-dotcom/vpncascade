#!/usr/bin/env bash
# vpncascade — nginx как SNI-роутер :443 + сайт-заглушка (только domain-режим Москвы).
# stream (ssl_preread, БЕЗ терминации TLS) разводит по SNI:
#   naive_sni  -> 127.0.0.1:9443  (sing-box naive)
#   www_sni    -> 127.0.0.1:11443 (sing-box reality; если вход reality включён)
#   default    -> 127.0.0.1:8443  (nginx https: ws по пути, grpc по пути, заглушка)
# Заглушка терминирует TLS тем же LE-сертом, что и sing-box.
#
# Требуются переменные окружения (ставит role-moscow):
#   NGX_ENTRY_IP NGX_BASE NGX_WWW_SNI NGX_NAIVE_SNI NGX_CERT_BASE NGX_WS_PATH NGX_GRPC_SVC
#   NGX_HAS_NAIVE NGX_HAS_WS NGX_HAS_GRPC NGX_HAS_REALITY  (1/0)

nginx_sni_setup() {
  apt_install nginx libnginx-mod-stream
  install -d -m755 /var/www/holding
  if [ ! -s /var/www/holding/index.html ]; then
    install -m644 "$VC_TPL/web/holding-index.html" /var/www/holding/index.html 2>/dev/null || \
      printf '<!doctype html><meta charset=utf-8><title>Coming soon</title><h1>Website under construction</h1>\n' > /var/www/holding/index.html
  fi

  # --- vhost заглушки + входы по пути (ws/grpc) ---
  local crt="/etc/sing-box/${NGX_CERT_BASE}.crt" key="/etc/sing-box/${NGX_CERT_BASE}.key"
  local vhost=/etc/nginx/sites-available/vpncascade-page
  {
    printf 'server {\n'
    printf '    listen 127.0.0.1:8443 ssl http2 default_server;\n'   # http2 на listen — совместимо с nginx 1.18–1.24
    printf '    server_name %s;\n' "$NGX_BASE"   # www_sni уходит в reality (11443), не в nginx
    printf '    ssl_certificate     %s;\n' "$crt"
    printf '    ssl_certificate_key %s;\n' "$key"
    printf '    root /var/www/holding;\n    index index.html;\n'
    if [ "${NGX_HAS_WS:-0}" = 1 ]; then
      printf '    location = %s {\n' "$NGX_WS_PATH"
      printf '        proxy_pass http://127.0.0.1:10000;\n'
      printf '        proxy_http_version 1.1;\n'
      printf '        proxy_set_header Upgrade $http_upgrade;\n'
      printf '        proxy_set_header Connection "upgrade";\n'
      printf '        proxy_set_header Host $host;\n'
      printf '    }\n'
    fi
    if [ "${NGX_HAS_GRPC:-0}" = 1 ]; then
      printf '    location ^~ /%s {\n' "$NGX_GRPC_SVC"
      printf '        grpc_pass grpc://127.0.0.1:10001;\n'
      printf '        grpc_set_header Host $host;\n'
      printf '        grpc_read_timeout 1h; grpc_send_timeout 1h; grpc_socket_keepalive on;\n'
      printf '        client_max_body_size 0; client_body_timeout 1h;\n'
      printf '    }\n'
    fi
    printf '    location / { try_files $uri $uri/ =404; }\n}\n'
  } > "$vhost"
  ln -sf "$vhost" /etc/nginx/sites-enabled/vpncascade-page
  rm -f /etc/nginx/sites-enabled/default

  # --- stream SNI-роутер (top-level, вне http{}) — идемпотентная врезка в nginx.conf ---
  local map_lines=""
  [ "${NGX_HAS_NAIVE:-0}" = 1 ]   && map_lines+="        ${NGX_NAIVE_SNI}  127.0.0.1:9443;\n"
  [ "${NGX_HAS_REALITY:-0}" = 1 ] && map_lines+="        ${NGX_WWW_SNI}  127.0.0.1:11443;\n"
  cp /etc/nginx/nginx.conf "$VC_STATE/backups/nginx.conf.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
  VC_STREAM_MAP="$map_lines" VC_STREAM_LISTEN="${NGX_ENTRY_IP}:443" python3 - <<'PY'
import os, re
f = "/etc/nginx/nginx.conf"
s = open(f).read()
begin, end = "# >>> vpncascade stream >>>", "# <<< vpncascade stream <<<"
s = re.sub(re.escape(begin) + r".*?" + re.escape(end) + r"\n?", "", s, flags=re.S)
block = (begin + "\n"
    "stream {\n"
    "    map $ssl_preread_server_name $vpncascade_backend {\n"
    + os.environ["VC_STREAM_MAP"].replace("\\n", "\n")
    + "        default  127.0.0.1:8443;\n"
    "    }\n"
    "    server {\n"
    f"        listen {os.environ['VC_STREAM_LISTEN']};\n"
    "        ssl_preread on;\n"
    "        proxy_pass $vpncascade_backend;\n"
    "    }\n"
    "}\n" + end + "\n")
s = s.rstrip() + "\n\n" + block
open(f, "w").write(s)
print("stream-блок врезан в nginx.conf")
PY

  if nginx -t 2>/dev/null; then
    systemctl enable nginx >/dev/null 2>&1 || true
    systemctl restart nginx
    ok "nginx SNI-роутер + заглушка подняты (:443 → naive/reality/ws/grpc)"
  else
    err "nginx -t не прошёл — откатываю nginx.conf"
    local last; last="$(ls -t "$VC_STATE"/backups/nginx.conf.* 2>/dev/null | head -1)"
    [ -n "$last" ] && cp "$last" /etc/nginx/nginx.conf
    nginx -t 2>&1 | sed 's/^/    /' >&2
    return 1
  fi
}
