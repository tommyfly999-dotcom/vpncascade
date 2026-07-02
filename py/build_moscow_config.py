#!/usr/bin/env python3
"""vpncascade — композитор конфига ВХОДА (Москва, sing-box), динамический hop.

  build_moscow_config.py --bundles bundles.json --moscow-inputs mi.json \
      --mode domain|reality --inputs naive,ws,grpc,reality,hy2 --entry-ip <ip> \
      [--base-domain d --naive-sni s --www-sni w] [--camouflage www.microsoft.com] \
      [--cert-dir /etc/sing-box] [--merge-into /etc/sing-box/config.json] [--out -]

- inbounds: набор входов по режиму; users[] ПУСТЫЕ (первого юзера добавляет vpnuser).
- outbounds: selector `hop`[auto, pol1..polN] + urltest-группы + ноги to-nl{sfx}-*  из бандлов.
- --merge-into: сохранить inbounds (с юзерами) существующего конфига, заменить только outbounds/route
  (для `add-exit`, чтобы не терять пользователей).
"""
import argparse, json, os, sys

HEALTH = "https://1.1.1.1/cdn-cgi/trace"


def suffix(i):        # слот 0 -> "", слот 1 -> "2", слот 2 -> "3" ...
    return "" if i == 0 else str(i + 1)


# ---------- входы (Москва) ----------
def build_inputs(mode, inputs, entry_ip, mi, dom, cert_dir, camouflage):
    # внутренний SOCKS: сюда сливают mieru-вход и tgbot, им же пользуется canary-проба.
    # Маршрутизируется через route.final=hop, как весь трафик.
    ib = [{"type": "socks", "tag": "socks-in", "listen": "127.0.0.1", "listen_port": 1081}]
    if mode == "reality":
        # без домена: VLESS+Reality напрямую на :443 (крадёт handshake camouflage)
        r = mi["reality"]
        ib.append({
            "type": "vless", "tag": "reality-in", "listen": "0.0.0.0", "listen_port": 443,
            "users": [],
            "tls": {"enabled": True, "server_name": camouflage,
                    "reality": {"enabled": True,
                                "handshake": {"server": camouflage, "server_port": 443},
                                "private_key": r["private_key"], "short_id": [r["short_id"]]}},
        })
        if "mieru" in inputs:
            pass  # mieru-вход = отдельный демон mita (mieru.sh), не sing-box
        return ib

    # domain-режим: входы за nginx-SNI-роутером (кроме hy2 — прямой UDP)
    naive_sni = dom["naive_sni"]; www_sni = dom["www_sni"]
    # серт — один мульти-SAN LE-серт под именем cert_base (покрывает base/www/naive как SAN)
    cbase = dom.get("cert_base") or naive_sni
    crt = os.path.join(cert_dir, f"{cbase}.crt"); key = os.path.join(cert_dir, f"{cbase}.key")
    if "naive" in inputs:
        ib.append({"type": "naive", "tag": "naive-in", "listen": "127.0.0.1", "listen_port": 9443,
                   "users": [], "tls": {"enabled": True, "server_name": naive_sni,
                                        "certificate_path": crt, "key_path": key}})
    if "ws" in inputs:
        ib.append({"type": "vless", "tag": "vless-ws-in", "listen": "127.0.0.1", "listen_port": 10000,
                   "users": [], "transport": {"type": "ws", "path": mi["ws_path"]}})
    if "grpc" in inputs:
        ib.append({"type": "vless", "tag": "vless-grpc-in", "listen": "127.0.0.1", "listen_port": 10001,
                   "users": [], "transport": {"type": "grpc", "service_name": mi["grpc_service"]}})
    if "reality" in inputs:
        r = mi["reality"]
        ib.append({"type": "vless", "tag": "reality-in", "listen": "127.0.0.1", "listen_port": 11443,
                   "users": [], "tls": {"enabled": True, "server_name": www_sni,
                                        "reality": {"enabled": True,
                                                    "handshake": {"server": "127.0.0.1", "server_port": 8443},
                                                    "private_key": r["private_key"], "short_id": [r["short_id"]]}}})
    if "hy2" in inputs:
        ib.append({"type": "hysteria2", "tag": "hy2-client-in", "listen": entry_ip, "listen_port": 443,
                   "users": [], "tls": {"enabled": True, "server_name": naive_sni,
                                        "certificate_path": crt, "key_path": key}})
    return ib


# ---------- ноги (прыжок Москва -> выход) ----------
def leg_outbounds(bundles):
    """Возвращает (leg_tags_by_slot, all_leg_outbounds)."""
    per_slot = []      # список списков тегов
    obs = []
    for i, b in enumerate(bundles):
        sfx = suffix(i)
        base = f"to-nl{sfx}"
        ip = b["exit_ip"]; sni = b.get("sni", "")
        legs = b.get("legs", {})
        tags = []
        utls = {"enabled": True, "fingerprint": "chrome"}
        if "ws" in legs:
            L = legs["ws"]; t = f"{base}-ws"; tags.append(t)
            obs.append({"type": "vless", "tag": t, "server": ip, "server_port": L["port"], "uuid": L["uuid"],
                        "tls": {"enabled": True, "server_name": sni, "utls": utls},
                        "transport": {"type": "ws", "path": L["path"]}})
        if "hy2" in legs:
            L = legs["hy2"]; t = f"{base}-hy2"; tags.append(t)
            obs.append({"type": "hysteria2", "tag": t, "server": ip, "server_port": L["port"],
                        "password": L["password"], "tls": {"enabled": True, "server_name": sni}})
        if "naive" in legs:
            L = legs["naive"]; t = f"{base}-naive"; tags.append(t)
            obs.append({"type": "naive", "tag": t, "server": ip, "server_port": L["port"],
                        "username": L["user"], "password": L["password"],
                        "tls": {"enabled": True, "server_name": sni}})
        if "grpc" in legs:
            L = legs["grpc"]; t = f"{base}-grpc"; tags.append(t)
            obs.append({"type": "vless", "tag": t, "server": ip, "server_port": L["port"], "uuid": L["uuid"],
                        "tls": {"enabled": True, "server_name": sni, "utls": utls},
                        "transport": {"type": "grpc", "service_name": L["service"]}})
        if "reality" in legs:
            L = legs["reality"]; t = f"{base}-reality"; tags.append(t)
            rsni = L.get("sni", "www.microsoft.com")
            obs.append({"type": "vless", "tag": t, "server": ip, "server_port": L["port"], "uuid": L["uuid"],
                        "flow": "xtls-rprx-vision",
                        "tls": {"enabled": True, "server_name": rsni, "utls": utls,
                                "reality": {"enabled": True, "public_key": L["pbk"], "short_id": L["sid"]}}})
        if "mieru" in legs:
            t = f"{base}-mieru"; tags.append(t)
            obs.append({"type": "socks", "tag": t, "server": "127.0.0.1", "server_port": 1086 + i})
        per_slot.append(tags)
    return per_slot, obs


def build_outbounds(bundles):
    per_slot, leg_obs = leg_outbounds(bundles)
    all_tags = [t for tags in per_slot for t in tags]
    if not all_tags:
        raise SystemExit("build_moscow_config: в бандлах нет ни одной ноги")
    pol_names = [f"pol{i+1}" for i in range(len(per_slot))]
    hop = {"type": "selector", "tag": "hop", "outbounds": ["auto"] + pol_names, "default": "auto"}
    auto = {"type": "urltest", "tag": "auto", "outbounds": all_tags,
            "url": HEALTH, "interval": "1m", "tolerance": 50, "interrupt_exist_connections": True}
    groups = [hop, auto]
    for name, tags in zip(pol_names, per_slot):
        groups.append({"type": "urltest", "tag": name, "outbounds": tags,
                       "url": HEALTH, "interval": "1m", "tolerance": 50})
    return groups + leg_obs + [{"type": "direct", "tag": "direct"}]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundles", default=None, help="JSON-массив декодированных бандлов (или stdin)")
    ap.add_argument("--moscow-inputs", required=False)
    ap.add_argument("--mode", choices=["domain", "reality"], required=True)
    ap.add_argument("--inputs", default="naive,ws,grpc,reality,hy2")
    ap.add_argument("--entry-ip", default="127.0.0.1")
    ap.add_argument("--base-domain", default="")
    ap.add_argument("--naive-sni", default="")
    ap.add_argument("--www-sni", default="")
    ap.add_argument("--cert-base", default="", help="имя LE-серта (мульти-SAN); по умолч. = naive-sni")
    ap.add_argument("--camouflage", default="www.microsoft.com")
    ap.add_argument("--cert-dir", default="/etc/sing-box")
    ap.add_argument("--merge-into", default=None, help="сохранить inbounds из этого конфига, заменить outbounds")
    ap.add_argument("--out", default="-")
    a = ap.parse_args()

    bundles = json.loads(open(a.bundles).read() if a.bundles else sys.stdin.read())
    if isinstance(bundles, dict):
        bundles = [bundles]
    mi = json.loads(open(a.moscow_inputs).read()) if a.moscow_inputs else {}
    inputs = [x.strip() for x in a.inputs.split(",") if x.strip()]
    dom = {"base": a.base_domain, "naive_sni": a.naive_sni, "www_sni": a.www_sni,
           "cert_base": a.cert_base or a.naive_sni}

    outbounds = build_outbounds(bundles)

    if a.merge_into and os.path.exists(a.merge_into):
        cfg = json.load(open(a.merge_into))
        cfg["outbounds"] = outbounds
        cfg["route"] = {"final": "hop"}
    else:
        inbounds = build_inputs(a.mode, inputs, a.entry_ip, mi, dom, a.cert_dir, a.camouflage)
        cfg = {
            "log": {"level": "warn", "timestamp": True},
            "inbounds": inbounds,
            "outbounds": outbounds,
            "route": {"final": "hop"},
            "experimental": {
                "clash_api": {"external_controller": "127.0.0.1:9090", "secret": mi.get("clash_secret", "")},
                "cache_file": {"enabled": True, "path": "/var/lib/sing-box/cache.db"},
            },
        }

    text = json.dumps(cfg, ensure_ascii=False, indent=2)
    if a.out == "-":
        sys.stdout.write(text + "\n")
    else:
        open(a.out, "w").write(text + "\n")


if __name__ == "__main__":
    main()
