#!/usr/bin/env bash
# vpncascade — общая библиотека. Источается ролями (role-*.sh) и модулями.
# Ничего не выполняет при source, только определяет функции и переменные.
#
# ВАЖНЫЕ уроки, зашитые здесь (см. patches в приватном репо ms):
#  - apply_singbox(): НИКОГДА `check && restart` (set -e не рвёт && ) — только if/then/else с откатом.
#  - в /etc/sing-box РОВНО ОДИН .json (служба склеивает директорию); бэкапы — под /var, не в /etc/sing-box.
#  - ask/confirm читают из /dev/tty — иначе при `curl | bash` stdin занят скриптом и read не работает.
#  - argv-only, без bash -c со вставкой переменных (инъекции).

# --- пути ---------------------------------------------------------------------
VC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VC_LIB="$VC_ROOT/lib"
VC_PY="$VC_ROOT/py"
VC_TPL="$VC_ROOT/templates"
VC_MODULES="$VC_ROOT/modules"
VC_CLIENT="$VC_ROOT/client"
VC_ETC="/etc/vpncascade"          # рантайм-состояние и секреты (0700)
VC_STATE="/var/lib/vpncascade"    # изменяемые данные (mon.json, бэкапы)
export VC_ROOT VC_LIB VC_PY VC_TPL VC_MODULES VC_CLIENT VC_ETC VC_STATE

# --- вывод (в stderr, чтобы не пачкать stdout, который ловят $(ask ...)) -------
if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
  _C_R=$'\033[31m'; _C_G=$'\033[32m'; _C_Y=$'\033[33m'; _C_C=$'\033[36m'; _C_D=$'\033[2m'; _C_B=$'\033[1m'; _C_0=$'\033[0m'
else
  _C_R=""; _C_G=""; _C_Y=""; _C_C=""; _C_D=""; _C_B=""; _C_0=""
fi
log()  { printf '%s•%s %s\n' "$_C_C" "$_C_0" "$*" >&2; }
ok()   { printf '%s✓%s %s\n' "$_C_G" "$_C_0" "$*" >&2; }
warn() { printf '%s!%s %s\n' "$_C_Y" "$_C_0" "$*" >&2; }
err()  { printf '%s✗%s %s\n' "$_C_R" "$_C_0" "$*" >&2; }
die()  { err "$*"; exit 1; }
hr()   { printf '%s%s%s\n' "$_C_D" "────────────────────────────────────────────────────────────" "$_C_0" >&2; }
title(){ printf '\n%s%s%s\n' "$_C_B" "$*" "$_C_0" >&2; hr; }

# --- ввод (всегда из /dev/tty; работает под `curl | bash`) --------------------
_tty() { [ -r /dev/tty ]; }
ask() {  # ask "prompt" "default" -> печатает ответ в stdout
  local prompt="$1" def="${2:-}" ans
  if [ "${VC_NONINTERACTIVE:-0}" = 1 ]; then printf '%s' "$def"; return; fi
  if [ -n "$def" ]; then prompt="$prompt ${_C_D}[$def]${_C_0}"; fi
  printf '%s: ' "$prompt" > /dev/tty
  IFS= read -r ans < /dev/tty || ans=""
  printf '%s' "${ans:-$def}"
}
ask_req() {  # обязательный непустой ответ
  local prompt="$1" def="${2:-}" a
  while :; do a="$(ask "$prompt" "$def")"; [ -n "$a" ] && { printf '%s' "$a"; return; }; warn "нужно значение" ; done
}
ask_secret() {  # без эха
  local prompt="$1" ans
  if [ "${VC_NONINTERACTIVE:-0}" = 1 ]; then printf '%s' "${2:-}"; return; fi
  printf '%s: ' "$prompt" > /dev/tty
  stty -echo < /dev/tty 2>/dev/null; IFS= read -r ans < /dev/tty || ans=""; stty echo < /dev/tty 2>/dev/null
  printf '\n' > /dev/tty
  printf '%s' "$ans"
}
confirm() {  # confirm "prompt" "Y|N(default)" -> rc 0/1
  local prompt="$1" def="${2:-N}" ans hint="[y/N]"
  [ "$def" = Y ] && hint="[Y/n]"
  if [ "${VC_NONINTERACTIVE:-0}" = 1 ]; then [ "$def" = Y ]; return; fi
  printf '%s %s ' "$prompt" "$hint" > /dev/tty
  IFS= read -r ans < /dev/tty || ans=""
  ans="${ans:-$def}"
  case "$ans" in [Yy]*) return 0;; *) return 1;; esac
}

# --- окружение ----------------------------------------------------------------
require_root() { [ "$(id -u)" = 0 ] || die "нужен root (sudo -i, затем запусти снова)"; }
need_cmd() { command -v "$1" >/dev/null 2>&1; }

os_detect() {
  OS_ID="unknown"; OS_VER=""; OS_PRETTY=""
  if [ -r /etc/os-release ]; then . /etc/os-release; OS_ID="${ID:-unknown}"; OS_VER="${VERSION_ID:-}"; OS_PRETTY="${PRETTY_NAME:-}"; fi
  case "$(uname -m)" in
    x86_64|amd64)  ARCH_DEB=amd64; ARCH_TAG=amd64;  ARCH_MAC=x86_64;;
    aarch64|arm64) ARCH_DEB=arm64; ARCH_TAG=arm64;  ARCH_MAC=arm64;;
    *)             ARCH_DEB=amd64; ARCH_TAG=amd64;  ARCH_MAC=x86_64; warn "неизвестная архитектура $(uname -m), беру amd64";;
  esac
  export OS_ID OS_VER OS_PRETTY ARCH_DEB ARCH_TAG ARCH_MAC
}

apt_install() {  # apt_install pkg1 pkg2 ...
  local miss=() p
  for p in "$@"; do dpkg -s "$p" >/dev/null 2>&1 || miss+=("$p"); done
  [ ${#miss[@]} -eq 0 ] && return 0
  log "apt install: ${miss[*]}"
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${miss[@]}" >/dev/null
}

# --- сеть ----------------------------------------------------------------------
public_ip() {  # лучший-эффорт публичный IPv4
  local ip
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)"
  if [ -z "$ip" ] || printf '%s' "$ip" | grep -qE '^(10\.|127\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)'; then
    ip="$(curl -fsSL --max-time 6 https://api.ipify.org 2>/dev/null || true)"
  fi
  printf '%s' "$ip"
}
derive_egress() {  # derive_egress <dest_ip> -> src IP, которым этот сервер выходит к dest
  ip route get "$1" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1
}
is_ipv4() { printf '%s' "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }

# --- генераторы секретов -------------------------------------------------------
rand_hex()   { openssl rand -hex "${1:-16}"; }
rand_word()  { openssl rand -base64 "$(( ${1:-18} ))" | tr -dc 'A-Za-z0-9' | head -c "${2:-24}"; }
gen_uuid()   { if need_cmd sing-box; then sing-box generate uuid; else python3 -c 'import uuid;print(uuid.uuid4())'; fi; }

# --- ufw ----------------------------------------------------------------------
ufw_ensure() {  # включает ufw, ПРЕДВАРИТЕЛЬНО разрешив текущий SSH-порт (анти-локаут)
  apt_install ufw
  local sshport="${1:-22}"
  ufw allow "${sshport}/tcp" >/dev/null 2>&1 || true
  yes | ufw enable >/dev/null 2>&1 || ufw --force enable >/dev/null 2>&1 || true
}
ufw_allow() { ufw allow "$@" >/dev/null 2>&1 || true; }
ufw_allow_from() {  # ufw_allow_from <ip> <port> <proto> <comment>
  ufw allow from "$1" to any port "$2" proto "$3" comment "$4" >/dev/null 2>&1 || true
}

# --- sing-box -----------------------------------------------------------------
install_singbox() {
  if need_cmd sing-box; then ok "sing-box уже стоит: $(sing-box version 2>/dev/null | head -1)"; return 0; fi
  log "ставлю sing-box (официальный deb-репозиторий)…"
  apt_install curl ca-certificates
  bash <(curl -fsSL https://sing-box.app/deb-install.sh) || die "установка sing-box не удалась"
  need_cmd sing-box || die "sing-box не появился в PATH после установки"
  ok "sing-box: $(sing-box version 2>/dev/null | head -1)"
}

# apply_singbox <candidate.json> — атомарно применяет конфиг с проверкой и откатом.
# КЛЮЧЕВОЙ инвариант: рестарт только ЕСЛИ `sing-box check -C` прошёл (директория, ловит склейку),
# иначе восстанавливаем бэкап. Никаких `check && restart`.
apply_singbox() {
  local candidate="$1" live="/etc/sing-box/config.json"
  [ -f "$candidate" ] || die "apply_singbox: нет файла $candidate"
  install -d -m755 /etc/sing-box
  install -d -m750 "$VC_STATE/backups"
  # инвариант «один .json»: посторонние конфиги ломают склейку
  local extra
  extra="$(find /etc/sing-box -maxdepth 1 -name '*.json' ! -name 'config.json' 2>/dev/null)"
  if [ -n "$extra" ]; then
    warn "в /etc/sing-box есть посторонние .json (служба их склеит):"; printf '%s\n' "$extra" >&2
    confirm "перенести их в $VC_STATE/backups?" Y && { while IFS= read -r f; do [ -n "$f" ] && mv "$f" "$VC_STATE/backups/"; done <<<"$extra"; }
  fi
  local bak=""
  if [ -f "$live" ]; then bak="$VC_STATE/backups/config.$(date +%Y%m%d-%H%M%S).json"; cp "$live" "$bak"; fi
  cp "$candidate" "$live.tmp" && mv "$live.tmp" "$live"
  chown root:sing-box "$live" 2>/dev/null || true
  chmod 640 "$live" 2>/dev/null || true
  if sing-box check -C /etc/sing-box; then
    systemctl enable sing-box >/dev/null 2>&1 || true
    systemctl restart sing-box
    ok "sing-box применён и перезапущен"
    return 0
  fi
  err "sing-box check провалился — откатываю"
  if [ -n "$bak" ] && [ -f "$bak" ]; then cp "$bak" "$live"; systemctl restart sing-box 2>/dev/null || true; warn "восстановлен предыдущий конфиг"; fi
  return 1
}

# --- состояние (JSON в /etc/vpncascade/state.json) ----------------------------
state_file() { printf '%s/state.json' "$VC_ETC"; }
state_init() { install -d -m700 "$VC_ETC"; [ -f "$(state_file)" ] || printf '{}\n' > "$(state_file)"; chmod 600 "$(state_file)"; }
state_get() {  # state_get key.path (dot-path) -> value | пусто
  python3 - "$(state_file)" "$1" <<'PY' 2>/dev/null
import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: d={}
for k in sys.argv[2].split('.'):
    if isinstance(d,dict) and k in d: d=d[k]
    else: sys.exit(0)
print(d if not isinstance(d,(dict,list)) else json.dumps(d,ensure_ascii=False))
PY
}
state_set() {  # state_set key.path value  (value как строка)
  state_init
  python3 - "$(state_file)" "$1" "$2" <<'PY'
import json,sys
f=sys.argv[1]
try: d=json.load(open(f))
except Exception: d={}
cur=d
ks=sys.argv[2].split('.')
for k in ks[:-1]: cur=cur.setdefault(k,{})
cur[ks[-1]]=sys.argv[3]
json.dump(d,open(f,'w'),ensure_ascii=False,indent=2)
PY
  chmod 600 "$(state_file)"
}

# --- рантайм-установка (персистентная копия + CLI vpncascade) -----------------
VC_SHARE="/usr/local/share/vpncascade"
# Копирует репозиторий в /usr/local/share/vpncascade и ставит CLI /usr/local/bin/vpncascade,
# чтобы сервисные команды (lock-msk/add-exit/add-user/status) работали после удаления временной распаковки.
vc_install_runtime() {
  install -d -m755 "$VC_SHARE"
  local d
  for d in lib py templates modules client; do
    [ -d "$VC_ROOT/$d" ] || continue
    rm -rf "${VC_SHARE:?}/$d"
    cp -a "$VC_ROOT/$d" "$VC_SHARE/$d"
  done
  cp -a "$VC_ROOT/VERSION" "$VC_SHARE/VERSION" 2>/dev/null || true
  cat > /usr/local/bin/vpncascade <<EOF
#!/usr/bin/env bash
exec bash "$VC_SHARE/lib/cli.sh" "\$@"
EOF
  chmod +x /usr/local/bin/vpncascade
  ok "CLI установлен: vpncascade (help — список команд)"
}

# secret_leg_field <file.json> <leg> <field> — печатает legs[leg][field] (или пусто).
secret_leg_field() {
  python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: d={}
print(d.get("legs",{}).get(sys.argv[2],{}).get(sys.argv[3],""))' "$1" "$2" "$3" 2>/dev/null
}

# exit_portspec <exit-secrets.json | bundle-json> — печатает «port proto tag» по каждой ноге.
exit_portspec() {
  python3 - "$1" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
proto={"hy2":"udp"}
for name,leg in d.get("legs",{}).items():
    print(leg.get("port"), proto.get(name,"tcp"), "vpncascade-"+name)
PY
}

# read_bundle_to <outfile> — читает многострочный join-бандл из /dev/tty до END-маркера.
read_bundle_to() {
  local out="$1" line got=0
  : > "$out"
  printf '%sВставь join-бандл выхода (вместе со строками BEGIN/END):%s\n' "$_C_D" "$_C_0" > /dev/tty
  while IFS= read -r line < /dev/tty; do
    printf '%s\n' "$line" >> "$out"
    case "$line" in *"END VPNCASCADE BUNDLE"*) got=1; break;; esac
  done
  [ "$got" = 1 ]
}

# --- прочее -------------------------------------------------------------------
pause_tty() { [ "${VC_NONINTERACTIVE:-0}" = 1 ] && return; printf '%s' "нажми Enter для продолжения…" > /dev/tty; IFS= read -r _ < /dev/tty || true; }
mask() { local s="$1"; [ ${#s} -le 8 ] && { printf '••••'; return; }; printf '%s…%s' "${s:0:4}" "${s: -4}"; }
