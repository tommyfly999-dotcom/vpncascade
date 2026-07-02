#!/usr/bin/env bash
# vpncascade — базовое укрепление сервера. Источается ролями; вызывается harden_base / harden_ssh.
#
# Уроки (patches):
#  - Ubuntu 24.04: SSH через ssh.socket, порт из sshd_config ИГНОРИРУЕТСЯ. НЕ меняем порт.
#    Правки авторизации — drop-in /etc/ssh/sshd_config.d/00-vpncascade.conf + `reload` (не restart).
#  - Никогда не отключать ssh.socket / не рестартить sshd из той же сессии — лок-аут.
#  - IPv4-only egress: выключаем IPv6 в ядре, иначе AAAA-резолв вешает соединения.

harden_base() {  # harden_base <ssh_port> <ipv6_off_default:Y|N>
  local sshport="${1:-22}" ipv6def="${2:-Y}"
  title "Базовое укрепление сервера"

  if confirm "Обновить пакеты (apt upgrade)? Может занять время" N; then
    log "apt update && upgrade…"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get -y -qq upgrade >/dev/null || warn "upgrade завершился с ошибкой (продолжаю)"
  fi

  apt_install ufw fail2ban ca-certificates curl openssl
  log "ufw: разрешаю SSH ($sshport/tcp) и включаю"
  ufw_ensure "$sshport"
  systemctl enable --now fail2ban >/dev/null 2>&1 || true
  ok "ufw + fail2ban активны"

  # Гарантируем нормальный ssh.service и наличие /run/sshd (грабля 24.04)
  if [ -d /run ] && ! [ -d /run/sshd ]; then mkdir -p /run/sshd && chmod 0755 /run/sshd; fi

  if confirm "Отключить IPv6-egress в ядре? (рекомендуется для IPv4-only выхода)" "$ipv6def"; then
    cat > /etc/sysctl.d/99-vpncascade-noipv6.conf <<'EOF'
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
EOF
    sysctl --system >/dev/null 2>&1 || true
    ok "IPv6 выключен (AAAA не будут вешать соединения)"
  fi
}

# Опциональное укрепление SSH-авторизации. По умолчанию НЕ трогаем (анти-локаут).
harden_ssh() {
  confirm "Укрепить SSH-авторизацию (ключ-онли, root без пароля)? Порт НЕ меняется" N || { log "SSH-авторизацию не трогаю"; return 0; }
  local akeys="/root/.ssh/authorized_keys"
  if [ ! -s "$akeys" ]; then
    warn "у root нет $akeys — ключ-онли ЗАЛОКИРУЕТ доступ. Пропускаю укрепление SSH."
    return 0
  fi
  install -d -m755 /etc/ssh/sshd_config.d
  cat > /etc/ssh/sshd_config.d/00-vpncascade.conf <<'EOF'
# vpncascade: только ключи, root без пароля. Порт не задаём (24.04 = ssh.socket).
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
  if sshd -t 2>/dev/null; then
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
    ok "SSH: ключ-онли (reload, сессия не разорвана; порт 22 не тронут)"
  else
    warn "sshd -t не прошёл — убираю drop-in, ничего не меняю"
    rm -f /etc/ssh/sshd_config.d/00-vpncascade.conf
  fi
}
