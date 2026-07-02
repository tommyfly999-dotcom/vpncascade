#!/usr/bin/env bash
# vpncascade — ufw-лок портов ног выхода. Источается role-exit.sh и cli.sh.
# Проблема курицы-яйца: при установке выхода Москвы ещё нет. Либо открыть миру + отложить,
# либо (если IP Москвы известен) сразу залочить только на него.

# exit_open_world <secrets.json> — открыть порты ног всему интернету (defer) + маркер pending.
exit_open_world() {
  local s="$1" port proto tag
  while read -r port proto tag; do
    [ -n "$port" ] || continue
    ufw allow "${port}/${proto}" comment "$tag OPEN-defer" >/dev/null 2>&1 || true
  done < <(exit_portspec "$s")
  install -d -m700 "$VC_ETC"
  cp "$s" "$VC_ETC/exit-secrets.json" 2>/dev/null || true
  : > "$VC_ETC/pending-lock"
  warn "порты ног ОТКРЫТЫ ВСЕМУ ИНТЕРНЕТУ (Москва ещё не задана)."
  warn "сканеры будут долбить — залочь сразу после установки Москвы:  vpncascade lock-msk <EGRESS_IP_МОСКВЫ>"
}

# exit_lock_to <msk_ip> <secrets.json> — оставить доступ к ногам только с IP Москвы.
exit_lock_to() {
  local ip="$1" s="$2" port proto tag
  is_ipv4 "$ip" || { err "не IPv4-адрес: $ip"; return 1; }
  while read -r port proto tag; do
    [ -n "$port" ] || continue
    ufw delete allow "${port}/${proto}" >/dev/null 2>&1 || true
    ufw allow from "$ip" to any port "$port" proto "$proto" comment "$tag from MSK" >/dev/null 2>&1 || true
  done < <(exit_portspec "$s")
  rm -f "$VC_ETC/pending-lock"
  state_set msk_ip "$ip"
  ok "порты ног залочены только на Москву ($ip)"
}
