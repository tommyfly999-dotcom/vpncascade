#!/usr/bin/env python3
"""vpncascade — генерация секретов. Всё случайно, ничего из репозитория.

  gensecrets.py exit  --legs ws,hy2,naive,grpc,mieru --sni <host|camouflage> --exit-ip <ip> [--label pol1]
  gensecrets.py moscow

Печатает JSON в stdout. Reality-ключи — через `sing-box generate reality-keypair`
(авторитетно); фолбэк на python-cryptography; в последнюю очередь (только dry-run) —
случайные 32 байта. НИКОГДА не через `xray x25519 -i` (он врёт в свежих сборках).
"""
import argparse, base64, json, os, secrets, subprocess, sys, uuid

# Фиксированные порты ног выхода (совпадают с боевой топологией).
PORTS = {"ws": 8444, "hy2": 8445, "mieru": 8447, "naive": 8449, "grpc": 8450, "reality": 8443}


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def reality_keypair():
    # 1) sing-box (источник правды)
    try:
        out = subprocess.run(["sing-box", "generate", "reality-keypair"],
                             capture_output=True, text=True, timeout=15)
        if out.returncode == 0:
            priv = pub = None
            for line in out.stdout.splitlines():
                low = line.lower()
                if "privatekey" in low.replace(" ", ""):
                    priv = line.split(":", 1)[1].strip()
                elif "publickey" in low.replace(" ", ""):
                    pub = line.split(":", 1)[1].strip()
            if priv and pub:
                return priv, pub
    except (OSError, subprocess.SubprocessError):
        pass  # OSError покрывает FileNotFoundError/NotADirectoryError/PermissionError
    # 2) python-cryptography (корректная X25519-пара)
    try:
        from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
        k = X25519PrivateKey.generate()
        return (b64url(k.private_bytes_raw()), b64url(k.public_key().public_bytes_raw()))
    except Exception:
        pass
    # 3) только для dry-run: формат валиден, пара НЕ настоящая
    sys.stderr.write("! reality-keypair: нет sing-box/cryptography — генерирую фиктивную пару (годится только для dry-run)\n")
    return b64url(secrets.token_bytes(32)), b64url(secrets.token_bytes(32))


def gen_exit(args):
    legs = [x.strip() for x in args.legs.split(",") if x.strip()]
    out = {"mode": args.mode, "exit_ip": args.exit_ip, "label": args.label or "exit",
           "sni": args.sni, "legs": {}}
    L = out["legs"]
    if "ws" in legs:
        L["ws"] = {"port": PORTS["ws"], "uuid": str(uuid.uuid4()), "path": "/" + secrets.token_hex(8)}
    if "hy2" in legs:
        L["hy2"] = {"port": PORTS["hy2"], "password": secrets.token_hex(16)}
    if "naive" in legs:
        L["naive"] = {"port": PORTS["naive"], "user": "hop" + secrets.token_hex(3), "password": secrets.token_hex(16)}
    if "grpc" in legs:
        L["grpc"] = {"port": PORTS["grpc"], "uuid": str(uuid.uuid4()), "service": secrets.token_hex(8)}
    if "reality" in legs:
        priv, pub = reality_keypair()
        L["reality"] = {"port": PORTS["reality"], "uuid": str(uuid.uuid4()),
                        "private_key": priv, "public_key": pub,
                        "short_id": secrets.token_hex(8), "sni": args.sni}
    if "mieru" in legs:
        L["mieru"] = {"port": PORTS["mieru"], "user": "hopmieru", "password": secrets.token_hex(16)}
    json.dump(out, sys.stdout, ensure_ascii=False, indent=2)


def gen_moscow(_args):
    priv, pub = reality_keypair()
    out = {
        "ws_path": "/" + secrets.token_hex(8),
        "grpc_service": secrets.token_hex(8),
        "reality": {"private_key": priv, "public_key": pub, "short_id": secrets.token_hex(8)},
        "clash_secret": secrets.token_hex(16),
    }
    json.dump(out, sys.stdout, ensure_ascii=False, indent=2)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    pe = sub.add_parser("exit")
    pe.add_argument("--mode", choices=["domain", "reality"], required=True)
    pe.add_argument("--legs", required=True)
    pe.add_argument("--sni", required=True)
    pe.add_argument("--exit-ip", required=True)
    pe.add_argument("--label", default="")
    pe.set_defaults(fn=gen_exit)
    pm = sub.add_parser("moscow")
    pm.set_defaults(fn=gen_moscow)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
