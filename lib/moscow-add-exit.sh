#!/usr/bin/env bash
# vpncascade — добавить ещё один зарубежный выход к работающей Москве (vpncascade add-exit).
# Вставляем новый бандл → пересобираем ТОЛЬКО outbounds (merge-into: юзеры/входы не трогаем) → apply.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/common.sh"
. "$HERE/mieru.sh"
require_root
[ "$(state_get role)" = moscow ] || die "add-exit — только на Москве"
title "Добавление зарубежного выхода"

install -d -m700 "$VC_ETC/bundles"
SLOT=0
while [ -f "$VC_ETC/bundles/slot${SLOT}.json" ]; do SLOT=$((SLOT+1)); done
[ "$SLOT" -lt 2 ] || warn "уже есть $SLOT выходов — дашборд показывает максимум 2 (каскад будет работать со всеми)"

bf="$VC_ETC/bundles/slot${SLOT}.raw"
read_bundle_to "$bf" || die "бандл без END-маркера"
python3 "$VC_PY/bundle.py" decode --in "$bf" > "$VC_ETC/bundles/slot${SLOT}.json" || die "бандл не принят"
lbl="$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(d.get("label"),d.get("mode"),d.get("exit_ip"))' "$VC_ETC/bundles/slot${SLOT}.json")"
ok "выход принят: $lbl"

python3 - "$VC_ETC"/bundles/slot*.json > "$VC_ETC/bundles.json" <<'PY'
import json,sys
print(json.dumps([json.load(open(f)) for f in sys.argv[1:]]))
PY

MODE="$(state_get mode)"; [ -n "$MODE" ] || MODE=domain
CAND="$(mktemp)"
python3 "$VC_PY/build_moscow_config.py" --bundles "$VC_ETC/bundles.json" --mode "$MODE" \
  --merge-into /etc/sing-box/config.json --out "$CAND"
apply_singbox "$CAND" || die "не удалось применить новый конфиг"
rm -f "$CAND"

# mieru-клиент для нового слота (если у выхода есть mieru-нога)
newbf="$VC_ETC/bundles/slot${SLOT}.json"
if python3 -c 'import json,sys;sys.exit(0 if "mieru" in json.load(open(sys.argv[1])).get("legs",{}) else 1)' "$newbf"; then
  eip="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["exit_ip"])' "$newbf")"
  muser="$(secret_leg_field "$newbf" mieru user)"; mpass="$(secret_leg_field "$newbf" mieru password)"
  mieru_client_setup "$SLOT" "$eip" "$muser" "$mpass" 8447
fi

eip="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["exit_ip"])' "$newbf")"
egr="$(derive_egress "$eip")"
ok "выход добавлен. На нём выполни:  vpncascade lock-msk ${egr:-<egress-IP-Москвы>}"
