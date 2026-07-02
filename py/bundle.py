#!/usr/bin/env python3
"""vpncascade — join-бандл: переносит параметры ног выхода на Москву.

  bundle.py encode [--in exit-secrets.json]   # выход -> печатает бандл в рамке
  bundle.py decode [--in bundle.txt]          # Москва -> печатает валидированный JSON ног

Бандл = base64(JSON) в рамке -----BEGIN VPNCASCADE BUNDLE-----.
Несёт ЖИВЫЕ секреты ног (uuid/пароли/reality-pbk) → показывается один раз, передаётся приватно.
`sig` = sha256 канонического JSON (без sig) — ловит порчу при копипасте (это НЕ подпись PKI).
"""
import argparse, base64, hashlib, json, sys, time

BEGIN = "-----BEGIN VPNCASCADE BUNDLE-----"
END = "-----END VPNCASCADE BUNDLE-----"


def canon(obj) -> str:
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sig_of(obj: dict) -> str:
    o = {k: v for k, v in obj.items() if k != "sig"}
    return hashlib.sha256(canon(o).encode()).hexdigest()


def read_in(path):
    data = open(path).read() if path else sys.stdin.read()
    return data


def encode(args):
    src = json.loads(read_in(args.infile))
    legs = {}
    for name, leg in src.get("legs", {}).items():
        if name == "reality":
            legs["reality"] = {"port": leg["port"], "uuid": leg["uuid"],
                               "pbk": leg["public_key"], "sid": leg["short_id"],
                               "sni": leg.get("sni", src.get("sni", "www.microsoft.com"))}
        else:
            legs[name] = dict(leg)  # ws/hy2/naive/grpc/mieru несут свои поля как есть
    obj = {"v": 1, "role": "exit", "mode": src["mode"], "exit_ip": src["exit_ip"],
           "label": src.get("label", "exit"), "sni": src.get("sni", ""),
           "legs": legs, "created": int(time.time())}
    obj["sig"] = sig_of(obj)
    blob = base64.b64encode(canon(obj).encode()).decode()
    # переносим по строкам, чтобы копипаст в терминал не рвался
    wrapped = "\n".join(blob[i:i + 76] for i in range(0, len(blob), 76))
    print(BEGIN)
    print(wrapped)
    print(END)


def decode(args):
    raw = read_in(args.infile)
    # выкинуть рамку и пробелы/переносы
    lines = []
    inside = False
    for ln in raw.splitlines():
        s = ln.strip()
        if s == BEGIN:
            inside = True; continue
        if s == END:
            break
        if inside or (BEGIN not in raw):
            lines.append(s)
    blob = "".join(lines).replace(" ", "")
    if not blob:
        sys.stderr.write("✗ пустой бандл\n"); sys.exit(2)
    try:
        obj = json.loads(base64.b64decode(blob).decode())
    except Exception as e:
        sys.stderr.write(f"✗ бандл не декодируется (повреждён при копировании?): {e}\n"); sys.exit(2)
    if obj.get("sig") and obj["sig"] != sig_of(obj):
        sys.stderr.write("✗ контрольная сумма бандла не сошлась — скопирован не полностью/с искажением\n"); sys.exit(3)
    if obj.get("v") != 1 or obj.get("role") != "exit":
        sys.stderr.write("✗ не похоже на бандл выхода vpncascade\n"); sys.exit(4)
    json.dump(obj, sys.stdout, ensure_ascii=False, indent=2)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    pe = sub.add_parser("encode"); pe.add_argument("--in", dest="infile", default=None); pe.set_defaults(fn=encode)
    pd = sub.add_parser("decode"); pd.add_argument("--in", dest="infile", default=None); pd.set_defaults(fn=decode)
    a = ap.parse_args(); a.fn(a)


if __name__ == "__main__":
    main()
