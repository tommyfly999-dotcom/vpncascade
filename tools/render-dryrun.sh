#!/usr/bin/env bash
# vpncascade --dry-run: рендер всех конфигов с ФИКТИВНЫМИ секретами + валидация.
# Ничего в системе не меняет. Если есть sing-box — гоняет `sing-box check`, иначе JSON-парсер.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/vc-dryrun.XXXXXX")"
trap 'rm -rf "$W"' EXIT
FAIL=0

check_json() {  # check_json <file> <label>
  local f="$1" label="$2"
  if need_cmd sing-box; then
    if sing-box check -c "$f" >/dev/null 2>"$W/err"; then ok "sing-box check: $label"; else err "sing-box check FAIL: $label"; sed 's/^/    /' "$W/err" >&2; FAIL=1; fi
  else
    if python3 -m json.tool "$f" >/dev/null 2>"$W/err"; then ok "JSON ok (нет sing-box для полной проверки): $label"; else err "JSON FAIL: $label"; sed 's/^/    /' "$W/err" >&2; FAIL=1; fi
  fi
}

title "vpncascade dry-run — рендер конфигов (фиктивные секреты)"
need_cmd python3 || die "нужен python3"

# --- ВЫХОД: domain (все ноги) ---
log "exit/domain: gensecrets → build_exit_config"
python3 "$VC_PY/gensecrets.py" exit --mode domain --legs ws,hy2,naive,grpc,mieru \
  --sni exit1.example.com --exit-ip 203.0.113.10 --label pol1 > "$W/exit1.json"
python3 "$VC_PY/build_exit_config.py" --secrets "$W/exit1.json" --cert-dir "$W/certs" --out "$W/exit1-singbox.json"
check_json "$W/exit1-singbox.json" "exit domain (ws/hy2/naive/grpc)"

# --- ВЫХОД: reality-only ---
log "exit/reality: gensecrets → build_exit_config"
python3 "$VC_PY/gensecrets.py" exit --mode reality --legs reality,mieru \
  --sni www.microsoft.com --exit-ip 203.0.113.20 --label pol2 > "$W/exit2.json"
python3 "$VC_PY/build_exit_config.py" --secrets "$W/exit2.json" --cert-dir "$W/certs" --out "$W/exit2-singbox.json"
check_json "$W/exit2-singbox.json" "exit reality-only"

# --- БАНДЛЫ: encode → decode (проверка sig) ---
log "bundle: encode(exit1) → decode → проверка контрольной суммы"
python3 "$VC_PY/bundle.py" encode --in "$W/exit1.json" > "$W/bundle1.txt"
python3 "$VC_PY/bundle.py" encode --in "$W/exit2.json" > "$W/bundle2.txt"
python3 "$VC_PY/bundle.py" decode --in "$W/bundle1.txt" > "$W/dec1.json" && ok "bundle1 декодируется, sig сошёлся"
python3 "$VC_PY/bundle.py" decode --in "$W/bundle2.txt" > "$W/dec2.json" && ok "bundle2 декодируется, sig сошёлся"
python3 - "$W/dec1.json" "$W/dec2.json" > "$W/bundles.json" <<'PY'
import json,sys
print(json.dumps([json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))]))
PY

# --- МОСКВА: domain, 2 выхода (10 ног) ---
log "moscow/domain: gensecrets moscow → build_moscow_config (2 бандла)"
python3 "$VC_PY/gensecrets.py" moscow > "$W/mi.json"
python3 "$VC_PY/build_moscow_config.py" --bundles "$W/bundles.json" --moscow-inputs "$W/mi.json" \
  --mode domain --inputs naive,ws,grpc,reality,hy2 --entry-ip 198.51.100.5 \
  --base-domain example.com --naive-sni dl.example.com --www-sni www.example.com \
  --cert-dir "$W/certs" --out "$W/moscow-domain.json"
check_json "$W/moscow-domain.json" "moscow domain, 2 выхода"

# --- МОСКВА: reality-only, 1 выход ---
log "moscow/reality: build_moscow_config (1 бандл reality)"
python3 - "$W/dec2.json" > "$W/bundles-r.json" <<'PY'
import json,sys
print(json.dumps([json.load(open(sys.argv[1]))]))
PY
python3 "$VC_PY/build_moscow_config.py" --bundles "$W/bundles-r.json" --moscow-inputs "$W/mi.json" \
  --mode reality --inputs reality --entry-ip 198.51.100.9 \
  --camouflage www.microsoft.com --out "$W/moscow-reality.json"
check_json "$W/moscow-reality.json" "moscow reality-only, 1 выход"

# --- сводка тегов hop (визуальная проверка динамики) ---
log "hop-группы в moscow-domain:"
python3 - "$W/moscow-domain.json" >&2 <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
for o in d["outbounds"]:
    if o["type"] in ("selector","urltest"):
        print(f"    {o['tag']:6} -> {o['outbounds']}")
PY

hr
if [ "$FAIL" = 0 ]; then ok "dry-run: всё отрендерилось и прошло проверку"; else die "dry-run: были ошибки (см. выше)"; fi
