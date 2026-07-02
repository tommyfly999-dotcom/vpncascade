#!/usr/bin/env python3
# vpnuser — управление клиентскими пользователями входа (sing-box) на Москве.
# Порт из приватного репозитория ms: домены/ключи ВЫНЕСЕНЫ в /etc/vpncascade/vpnuser.json
# (де-хардкод), протоколы ограничены реально включёнными входами (VC["inputs"]).
import json, sys, subprocess, secrets, uuid, shutil, os, time, base64
from urllib.parse import quote

CFG = "/etc/sing-box/config.json"
BAK = "/etc/vpncascade/backups/sb-vpnuser.bak.json"   # под /etc — ProtectHome-песочница бота не мешает
REG = "/etc/vpncascade/registry.json"
VCCFG = os.environ.get("VPNCASCADE_VPNUSER_CFG", "/etc/vpncascade/vpnuser.json")

def _vc():
    try: return json.load(open(VCCFG))
    except Exception: return {}
VC = _vc()
MODE       = VC.get("mode", "domain")
ENTRY_IP   = VC.get("entry_ip", "")
BASE       = VC.get("base_domain", "")
NAIVE_SNI  = VC.get("naive_sni", "")
WWW_SNI    = VC.get("www_sni", "")
CAMO       = VC.get("camouflage", "www.microsoft.com")
WS_PATH    = VC.get("ws_path", "")
GRPC_SVC   = VC.get("grpc_service", "")
R_PUB      = VC.get("reality_pbk", "")
R_SID      = VC.get("reality_sid", "")
REALITY_SNI = WWW_SNI if MODE == "domain" else CAMO
ALL_PROTOS = ("naive", "ws", "hy2", "grpc", "reality")
PROTOS = tuple(p for p in ALL_PROTOS if p in VC.get("inputs", list(ALL_PROTOS)))
SUB_DIR = VC.get("sub_dir", "/var/www/holding/sub")
SUB_URLBASE = VC.get("sub_urlbase", "")

def reg_load():
    try: return json.load(open(REG))
    except Exception: return {}
def reg_save(r):
    os.makedirs(os.path.dirname(REG), exist_ok=True)
    json.dump(r, open(REG, "w"), indent=2); os.chmod(REG, 0o600)
def cfg_load(): return json.load(open(CFG))
def ib(d, tag):
    for i in d["inbounds"]:
        if i.get("tag") == tag: return i
    raise SystemExit("inbound не найден: " + tag + " (возможно, этот вход не включён на сервере)")

def apply(d):
    os.makedirs(os.path.dirname(BAK), exist_ok=True)
    shutil.copy(CFG, BAK)
    json.dump(d, open(CFG + ".tmp", "w"), indent=2); os.replace(CFG + ".tmp", CFG)
    subprocess.run(["chown", "root:sing-box", CFG]); subprocess.run(["chmod", "640", CFG])
    # -C (директория) ловит склейку лишних .json (урок patch 2026-06-06)
    r = subprocess.run(["sing-box", "check", "-C", "/etc/sing-box"], capture_output=True, text=True)
    if r.returncode != 0:
        shutil.copy(BAK, CFG); subprocess.run(["systemctl", "restart", "sing-box"])
        print("ОШИБКА конфига — выполнен откат:\n" + r.stderr); sys.exit(1)
    subprocess.run(["systemctl", "restart", "sing-box"])

def expand(t):
    if t in ("all", None): return list(PROTOS)
    if t in ALL_PROTOS:
        if t not in PROTOS:
            raise SystemExit(f"протокол {t} не включён на этом сервере (входы: {','.join(PROTOS)})")
        return [t]
    raise SystemExit("неизвестный протокол: " + str(t) + f" ({'|'.join(PROTOS)}|all)")

# --- ссылки (домены/ключи из VC-конфига) ---
def naive_link(n, pw): return f"naive+https://{n}:{pw}@{NAIVE_SNI}:443?padding=true#{n}"
def ws_link(n, u): return f"vless://{u}@{BASE}:443?type=ws&security=tls&host={BASE}&path={quote(WS_PATH, safe='')}&sni={BASE}&fp=chrome#{n}"
def hy2_link(n, pw): return f"hysteria2://{pw}@{NAIVE_SNI}:443?sni={NAIVE_SNI}#{n}"
def grpc_link(n, u): return f"vless://{u}@{ENTRY_IP}:443?type=grpc&serviceName={GRPC_SVC}&security=tls&sni={BASE}&fp=chrome&encryption=none#{n}"
def reality_link(n, u): return f"vless://{u}@{ENTRY_IP}:443?security=reality&encryption=none&flow=xtls-rprx-vision&type=tcp&sni={REALITY_SNI}&fp=chrome&pbk={R_PUB}&sid={R_SID}#{n}"

_LINK = {"naive": naive_link, "ws": ws_link, "hy2": hy2_link, "grpc": grpc_link, "reality": reality_link}

def _active_links(n, i):
    off = set(i.get("off", [])); out = []
    for p in ALL_PROTOS:
        if p in i and p not in off and p in _LINK:
            arg = i[p]
            out.append(_LINK[p](n, arg))
    return out

def _sub_path(tok): return os.path.join(SUB_DIR, tok)
def _sub_write(n, i):
    tok = i.get("sub")
    if not tok or not SUB_URLBASE: return
    os.makedirs(SUB_DIR, exist_ok=True)
    data = base64.b64encode(("\n".join(_active_links(n, i)) + "\n").encode()).decode()
    p = _sub_path(tok)
    with open(p, "w") as f: f.write(data)
    os.chmod(p, 0o644)
def _sub_remove(i):
    tok = i.get("sub")
    if tok:
        try: os.remove(_sub_path(tok))
        except Exception: pass

def c_sub(n):
    r = reg_load(); i = r.get(n)
    if not i: print("нет такого:", n); return
    if not SUB_URLBASE:
        print("подписка недоступна без домена — используй: vpnuser link", n); return
    if not i.get("sub"):
        i["sub"] = secrets.token_urlsafe(24); r[n] = i; reg_save(r)
    _sub_write(n, i)
    print(SUB_URLBASE + i["sub"])

def c_list():
    r = reg_load()
    if not r: print("нет управляемых пользователей"); return
    for n, i in r.items():
        off = set(i.get("off", []))
        act = [k for k in PROTOS if k in i and k not in off]
        s = f"  {n}: " + (", ".join(act) if act else "(нет активных)")
        if off: s += " · выкл: " + ",".join(sorted(off))
        exp = i.get("expiry")
        if exp:
            left = (exp - int(time.time())) // 86400
            s += (f" · до {left}д" if left >= 0 else " · ПРОСРОЧЕН")
        print(s)

def c_link(n):
    i = reg_load().get(n)
    if not i: print("нет такого:", n); return
    for p in ALL_PROTOS:
        if p in i and p in _LINK: print(_LINK[p](n, i[p]))

def c_add(n, t):
    r = reg_load(); i = r.get(n, {}); d = cfg_load(); ps = expand(t)
    if "naive" in ps and "naive" not in i:
        pw = secrets.token_hex(16); i["naive"] = pw
        ib(d, "naive-in")["users"].append({"username": n, "password": pw})
    if "ws" in ps and "ws" not in i:
        uu = str(uuid.uuid4()); i["ws"] = uu
        ib(d, "vless-ws-in")["users"].append({"uuid": uu})
    if "hy2" in ps and "hy2" not in i:
        pw = secrets.token_hex(16); i["hy2"] = pw
        ib(d, "hy2-client-in")["users"].append({"name": n, "password": pw})
    if "grpc" in ps and "grpc" not in i:
        uu = str(uuid.uuid4()); i["grpc"] = uu
        ib(d, "vless-grpc-in")["users"].append({"uuid": uu})
    if "reality" in ps and "reality" not in i:
        uu = str(uuid.uuid4()); i["reality"] = uu
        ib(d, "reality-in")["users"].append({"uuid": uu, "flow": "xtls-rprx-vision"})
    r[n] = i; apply(d); reg_save(r); _sub_write(n, i)
    print(f"добавлен {n}:"); c_link(n)

def c_del(n, t):
    r = reg_load(); i = r.get(n)
    if not i: print("нет такого:", n); return
    d = cfg_load(); ps = expand(t); off = set(i.get("off", [])); changed = False
    tagmap = {"naive": ("naive-in", "username"), "ws": ("vless-ws-in", "uuid"),
              "hy2": ("hy2-client-in", "name"), "grpc": ("vless-grpc-in", "uuid"),
              "reality": ("reality-in", "uuid")}
    for p in ALL_PROTOS:
        if p in ps and p in i:
            if p not in off:
                tag, field = tagmap[p]
                b = ib(d, tag)
                val = n if field in ("username", "name") else i[p]
                b["users"] = [u for u in b["users"] if u.get(field) != val]; changed = True
            i.pop(p); off.discard(p)
    if off: i["off"] = sorted(off)
    else: i.pop("off", None)
    if any(k in i for k in ALL_PROTOS): r[n] = i
    else: r.pop(n, None)
    if changed: apply(d)
    reg_save(r)
    if n in r: _sub_write(n, r[n])
    else: _sub_remove(i)
    print(f"удалён {n} ({t})")

def _remove_from_cfg(d, name, i, p):
    tagmap = {"naive": ("naive-in", "username"), "ws": ("vless-ws-in", "uuid"),
              "hy2": ("hy2-client-in", "name"), "grpc": ("vless-grpc-in", "uuid"),
              "reality": ("reality-in", "uuid")}
    tag, field = tagmap[p]; b = ib(d, tag)
    val = name if field in ("username", "name") else i.get(p)
    b["users"] = [u for u in b["users"] if u.get(field) != val]

def _add_to_cfg(d, name, i, p):
    if p == "naive": ib(d, "naive-in")["users"].append({"username": name, "password": i["naive"]})
    elif p == "ws": ib(d, "vless-ws-in")["users"].append({"uuid": i["ws"]})
    elif p == "hy2": ib(d, "hy2-client-in")["users"].append({"name": name, "password": i["hy2"]})
    elif p == "grpc": ib(d, "vless-grpc-in")["users"].append({"uuid": i["grpc"]})
    elif p == "reality": ib(d, "reality-in")["users"].append({"uuid": i["reality"], "flow": "xtls-rprx-vision"})

def c_disable(n, t):
    r = reg_load(); i = r.get(n)
    if not i: print("нет такого:", n); return
    d = cfg_load(); ps = expand(t); off = set(i.get("off", [])); changed = []
    for p in ps:
        if p in i and p not in off:
            _remove_from_cfg(d, n, i, p); off.add(p); changed.append(p)
    i["off"] = sorted(off); r[n] = i
    if changed: apply(d)
    reg_save(r); _sub_write(n, i)
    print(f"отключён {n}: " + (",".join(changed) or "(нечего)"))

def c_enable(n, t):
    r = reg_load(); i = r.get(n)
    if not i: print("нет такого:", n); return
    d = cfg_load(); ps = expand(t); off = set(i.get("off", [])); changed = []
    for p in ps:
        if p in off and p in i:
            _add_to_cfg(d, n, i, p); off.discard(p); changed.append(p)
    if off: i["off"] = sorted(off)
    else: i.pop("off", None)
    r[n] = i
    if changed: apply(d)
    reg_save(r); _sub_write(n, i)
    print(f"включён {n}: " + (",".join(changed) or "(нечего)"))

def c_expiry(n, val):
    r = reg_load(); i = r.get(n)
    if not i: print("нет такого:", n); return
    if val in ("never", "-", "0"):
        i.pop("expiry", None); print(f"{n}: срок снят")
    else:
        try: days = int(val)
        except ValueError: print("дни: число или never"); return
        i["expiry"] = int(time.time()) + days * 86400
        print(f"{n}: срок {days} дн")
    r[n] = i; reg_save(r)

def c_expire_sweep():
    r = reg_load(); now = int(time.time()); acted = []; d = None
    for n, i in r.items():
        exp = i.get("expiry"); off = set(i.get("off", []))
        act = [p for p in PROTOS if p in i and p not in off]
        if exp and now >= exp and act:
            if d is None: d = cfg_load()
            for p in act: _remove_from_cfg(d, n, i, p); off.add(p)
            i["off"] = sorted(off); acted.append(n)
    if d is not None: apply(d); reg_save(r)
    print("просрочены и отключены: " + ", ".join(acted) if acted else "нет просроченных")

def usage():
    print("vpnuser list | link <имя> | sub <имя>")
    print(f"vpnuser add <имя> [{'|'.join(PROTOS)}|all]")
    print("vpnuser del <имя> [proto|all] | disable <имя> [proto|all] | enable <имя> [proto|all]")
    print("vpnuser expiry <имя> <дни|never> | expire-sweep")

def main():
    a = sys.argv[1:]
    if not a: usage(); return
    cmd = a[0]
    if cmd == "list": c_list()
    elif cmd == "link" and len(a) > 1: c_link(a[1])
    elif cmd == "add" and len(a) > 1: c_add(a[1], a[2] if len(a) > 2 else "all")
    elif cmd == "del" and len(a) > 1: c_del(a[1], a[2] if len(a) > 2 else "all")
    elif cmd == "disable" and len(a) > 1: c_disable(a[1], a[2] if len(a) > 2 else "all")
    elif cmd == "enable" and len(a) > 1: c_enable(a[1], a[2] if len(a) > 2 else "all")
    elif cmd == "expiry" and len(a) > 2: c_expiry(a[1], a[2])
    elif cmd == "expire-sweep": c_expire_sweep()
    elif cmd == "sub" and len(a) > 1: c_sub(a[1])
    else: usage()


if __name__ == "__main__":
    main()
