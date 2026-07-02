#!/usr/bin/env bash
# vpncascade — Mieru (enfein/mieru). Отдельный демон mita (сервер) + mieru (клиент).
# Пиннинг версии 3.34.0 (проверенная в боевой топологии).
# Клиент читает конфиг из $HOME/.config/mieru → у каждого экземпляра свой HOME (свой socks/rpc порт).

MIERU_VER="${MIERU_VER:-3.34.0}"

_mieru_deb() {  # _mieru_deb <mita|mieru>  → ставит .deb нужной архитектуры
  local pkg="$1"
  command -v "$pkg" >/dev/null 2>&1 && { ok "$pkg уже стоит"; return 0; }
  os_detect
  local url="https://github.com/enfein/mieru/releases/download/v${MIERU_VER}/${pkg}_${MIERU_VER}_${ARCH_DEB}.deb"
  local tmp; tmp="$(mktemp)"
  log "качаю $pkg $MIERU_VER ($ARCH_DEB)…"
  curl -fsSL "$url" -o "$tmp" || die "не скачался $url"
  dpkg -i "$tmp" >/dev/null 2>&1 || { apt-get -f install -y -qq >/dev/null 2>&1; dpkg -i "$tmp" >/dev/null 2>&1; }
  rm -f "$tmp"
  command -v "$pkg" >/dev/null 2>&1 || die "$pkg не появился после установки"
  ok "$pkg установлен"
}

# --- ВЫХОД: mita как нога (egress = direct в интернет) ---
mita_exit_setup() {  # mita_exit_setup <user> <password> [<port=8447>]
  local user="$1" pass="$2" port="${3:-8447}"
  _mieru_deb mita
  local cfg; cfg="$(mktemp)"
  cat > "$cfg" <<EOF
{
  "portBindings": [{ "port": $port, "protocol": "TCP" }],
  "users": [{ "name": "$user", "password": "$pass" }],
  "mtu": 1400,
  "loggingLevel": "INFO"
}
EOF
  mita apply config "$cfg" && rm -f "$cfg"
  mita start >/dev/null 2>&1 || true
  systemctl enable mita >/dev/null 2>&1 || true
  ok "mita (нога Mieru) на :$port, пользователь $user"
}

# --- МОСКВА: mita как ВХОД, egress → каскад (socks 1081) ---
mita_moscow_input_setup() {  # mita_moscow_input_setup <user> <password> [<port=2087>]
  local user="$1" pass="$2" port="${3:-2087}"
  _mieru_deb mita
  local cfg; cfg="$(mktemp)"
  cat > "$cfg" <<EOF
{
  "portBindings": [{ "port": $port, "protocol": "TCP" }],
  "users": [{ "name": "$user", "password": "$pass" }],
  "mtu": 1400,
  "loggingLevel": "INFO",
  "egress": {
    "proxies": [
      { "name": "cascade", "protocol": "SOCKS5_PROXY_PROTOCOL", "host": "127.0.0.1", "port": 1081 }
    ],
    "rules": [
      { "ipRanges": ["*"], "domainNames": ["*"], "action": "PROXY", "proxyNames": ["cascade"] }
    ]
  }
}
EOF
  mita apply config "$cfg" && rm -f "$cfg"
  mita start >/dev/null 2>&1 || true
  systemctl enable mita >/dev/null 2>&1 || true
  ok "mita (вход Mieru) на :$port → каскад (socks 1081)"
}

# --- МОСКВА: mieru-КЛИЕНТ на нужный выход (нога to-nl{sfx}-mieru) ---
# mieru_client_setup <slot_index> <exit_ip> <user> <password> [<mieru_port=8447>]
mieru_client_setup() {
  local i="$1" exit_ip="$2" user="$3" pass="$4" mport="${5:-8447}"
  _mieru_deb mieru
  local socks=$((1086 + i)) rpc=$((8965 + i))
  local home="/var/lib/vpncascade/mieru-slot${i}"
  install -d -m700 "$home"
  local cfg; cfg="$(mktemp)"
  cat > "$cfg" <<EOF
{
  "profiles": [
    {
      "profileName": "slot${i}",
      "user": { "name": "$user", "password": "$pass" },
      "servers": [
        { "ipAddress": "$exit_ip", "portBindings": [{ "port": $mport, "protocol": "TCP" }] }
      ],
      "mtu": 1400,
      "multiplexing": { "level": "MULTIPLEXING_HIGH" }
    }
  ],
  "activeProfile": "slot${i}",
  "rpcPort": $rpc,
  "socks5Port": $socks,
  "loggingLevel": "INFO"
}
EOF
  HOME="$home" mieru apply config "$cfg" && rm -f "$cfg"
  local unit="/etc/systemd/system/vpncascade-mieru-slot${i}.service"
  cat > "$unit" <<EOF
[Unit]
Description=vpncascade mieru client slot${i} — нога to-nl mieru (socks 127.0.0.1:${socks})
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=HOME=${home}
ExecStart=/usr/bin/mieru start
ExecStop=/usr/bin/mieru stop
Restart=on-failure
RestartSec=15

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "vpncascade-mieru-slot${i}.service" >/dev/null 2>&1 || true
  ok "mieru-клиент slot${i} → ${exit_ip}:${mport} (socks 127.0.0.1:${socks})"
}
