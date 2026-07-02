#!/usr/bin/env python3
"""vpncascade — композитор конфига ВЫХОДА (sing-box).

  build_exit_config.py --secrets exit-secrets.json [--cert-dir /etc/sing-box] [--out /path|-]

Собирает inbounds для каждой присутствующей ноги. mieru НЕ здесь (отдельный демон mita).
Reality не требует серта (крадёт handshake); ws/hy2/naive/grpc — общий LE-серт <sni>.{crt,key}.
outbound всегда direct. Результат прогоняется через `sing-box check` вызывающим (apply_singbox).
"""
import argparse, json, os, sys


def cert_paths(cert_dir, sni):
    return os.path.join(cert_dir, f"{sni}.crt"), os.path.join(cert_dir, f"{sni}.key")


def build(secrets, cert_dir):
    sni = secrets.get("sni", "")
    legs = secrets.get("legs", {})
    crt, key = cert_paths(cert_dir, sni)
    tls_domain = {"enabled": True, "server_name": sni, "certificate_path": crt, "key_path": key}
    inbounds = []

    if "ws" in legs:
        L = legs["ws"]
        inbounds.append({
            "type": "vless", "tag": "hop-ws-in", "listen": "0.0.0.0", "listen_port": L["port"],
            "users": [{"uuid": L["uuid"]}],
            "tls": dict(tls_domain),
            "transport": {"type": "ws", "path": L["path"]},
        })
    if "hy2" in legs:
        L = legs["hy2"]
        inbounds.append({
            "type": "hysteria2", "tag": "hop-hy2-in", "listen": "0.0.0.0", "listen_port": L["port"],
            "users": [{"password": L["password"]}],
            "tls": dict(tls_domain),
        })
    if "naive" in legs:
        L = legs["naive"]
        inbounds.append({
            "type": "naive", "tag": "hop-naive-in", "listen": "0.0.0.0", "listen_port": L["port"],
            "users": [{"username": L["user"], "password": L["password"]}],
            "tls": dict(tls_domain),
        })
    if "grpc" in legs:
        L = legs["grpc"]
        inbounds.append({
            "type": "vless", "tag": "hop-grpc-in", "listen": "0.0.0.0", "listen_port": L["port"],
            "users": [{"uuid": L["uuid"]}],
            "tls": dict(tls_domain),
            "transport": {"type": "grpc", "service_name": L["service"]},
        })
    if "reality" in legs:
        L = legs["reality"]
        rsni = L.get("sni", "www.microsoft.com")
        inbounds.append({
            "type": "vless", "tag": "hop-reality-in", "listen": "0.0.0.0", "listen_port": L["port"],
            "users": [{"uuid": L["uuid"], "flow": "xtls-rprx-vision"}],
            "tls": {
                "enabled": True, "server_name": rsni,
                "reality": {
                    "enabled": True,
                    "handshake": {"server": rsni, "server_port": 443},
                    "private_key": L["private_key"],
                    "short_id": [L["short_id"]],
                },
            },
        })

    return {
        "log": {"level": "warn", "timestamp": True},
        "inbounds": inbounds,
        "outbounds": [{"type": "direct", "tag": "direct"}],
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--secrets", default=None, help="exit-secrets.json (или stdin)")
    ap.add_argument("--cert-dir", default="/etc/sing-box")
    ap.add_argument("--out", default="-")
    a = ap.parse_args()
    secrets = json.loads(open(a.secrets).read() if a.secrets else sys.stdin.read())
    cfg = build(secrets, a.cert_dir)
    text = json.dumps(cfg, ensure_ascii=False, indent=2)
    if a.out == "-":
        sys.stdout.write(text + "\n")
    else:
        open(a.out, "w").write(text + "\n")


if __name__ == "__main__":
    main()
