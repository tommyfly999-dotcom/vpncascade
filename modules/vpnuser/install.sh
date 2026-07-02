#!/usr/bin/env bash
# vpncascade — установка CLI vpnuser (управление клиентскими пользователями входа).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

require_root
[ -f "$VC_ETC/vpnuser.json" ] || warn "нет $VC_ETC/vpnuser.json — vpnuser не будет знать домены (создаётся установщиком Москвы)"
install -m755 "$VC_PY/vpnuser.py" /usr/local/bin/vpnuser
install -d -m750 "$VC_STATE/backups"
ok "vpnuser установлен (/usr/local/bin/vpnuser)"
