#!/usr/bin/env python3
"""client_bundle.py <username> — печатает бандл для Mac-клиента (naive + mieru + killswitch).
Читает vpnuser-конфиг, реестр юзеров и mieru-вход. Для терминального клиента нужен домен-режим
с входом naive (и/или mieru); в reality-only режиме терминального клиента нет — там ссылки (vpnuser link).
"""
import base64, json, os, sys

VCCFG = os.environ.get("VPNCASCADE_VPNUSER_CFG", "/etc/vpncascade/vpnuser.json")
REGP = os.environ.get("VPNCASCADE_REGISTRY", "/etc/vpncascade/registry.json")
MIP = os.environ.get("VPNCASCADE_MIERU_INPUT", "/etc/vpncascade/mieru-input.json")


def load(p, default=None):
    try:
        return json.load(open(p))
    except Exception:
        return default if default is not None else {}


def main():
    if len(sys.argv) < 2:
        sys.stderr.write("использование: client-bundle <имя-юзера>\n"); sys.exit(1)
    name = sys.argv[1]
    vc = load(VCCFG)
    reg = load(REGP)
    u = reg.get(name)
    if not u:
        sys.stderr.write(f"нет пользователя '{name}' (создай: vpncascade add-user {name})\n"); sys.exit(1)
    entry = vc.get("entry_ip", "")
    naive_sni = vc.get("naive_sni", "")
    out = {"v": 1, "role": "client", "label": name, "mode": vc.get("mode", "domain"),
           "entry_ip": entry, "killswitch_ips": [entry] if entry else []}
    if "naive" in u and naive_sni:
        out["naive"] = {"host": naive_sni, "user": name, "pass": u["naive"]}
    mi = load(MIP, {})
    if mi:
        out["mieru"] = {"host_ip": entry, "port": mi.get("port", 2087),
                        "user": mi.get("user"), "pass": mi.get("password")}
    if "naive" not in out and "mieru" not in out:
        sys.stderr.write("у этого юзера нет входов naive/mieru — Mac-терминал недоступен.\n"
                         "Используй ссылки для приложения (Hiddify/NekoBox): vpncascade link " + name + "\n")
        sys.exit(2)
    blob = base64.b64encode(json.dumps(out).encode()).decode()
    print("-----BEGIN VPNCASCADE CLIENT-----")
    print("\n".join(blob[i:i + 76] for i in range(0, len(blob), 76)))
    print("-----END VPNCASCADE CLIENT-----")


if __name__ == "__main__":
    main()
