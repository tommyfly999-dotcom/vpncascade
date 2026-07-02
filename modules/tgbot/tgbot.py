#!/usr/bin/env python3
"""vpncascade Telegram-бот — управление каскадом с телефона.
Самодостаточный, под де-хардкод-конфиг. Команды: /status /exit /users /adduser /link /legs /auth.
Мутации (переключение выхода, add-user, вкл/выкл ног) — за 2FA (TOTP), если задан totp_secret.
Привилегированные операции — через sudo vpncascade-admin (argv-only обёртка). Секретов в коде нет.
"""
import json, os, time, subprocess, urllib.request

try:
    import tomllib as _toml
    def _load_toml(p):
        return _toml.load(open(p, "rb"))
except ModuleNotFoundError:
    import tomli as _toml
    def _load_toml(p):
        return _toml.load(open(p, "rb"))

import pyotp
from telegram import Update, InlineKeyboardButton, InlineKeyboardMarkup
from telegram.ext import Application, CommandHandler, CallbackQueryHandler, ContextTypes

CONF = _load_toml(os.environ.get("VC_BOT_CONFIG", "/opt/vpncascade-bot/config.toml"))
TOKEN = CONF["token"]
CHAT_ID = int(CONF.get("allowed_chat_id", 0))
PROXY = CONF.get("proxy") or None
TOTP = CONF.get("totp_secret") or ""
AUTH_TTL = int(CONF.get("auth_ttl", 900))
CRED_TTL = int(CONF.get("cred_ttl", 600))
LABEL = CONF.get("label", "MSK")
CLASH_SECRET = CONF.get("clash_secret", "")
CLASH_HOP = "http://127.0.0.1:9090/proxies/hop"
MON_FILE = "/var/lib/vpncascade/mon.json"
ADMIN = ["sudo", "-n", "/usr/local/bin/vpncascade-admin"]

_authed_until = 0.0


# ---------- утилиты ----------
def _clash(method="GET", body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(CLASH_HOP, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    if CLASH_SECRET:
        req.add_header("Authorization", "Bearer " + CLASH_SECRET)
    with urllib.request.urlopen(req, timeout=4) as f:
        return json.load(f) if method == "GET" else None


def hop_now_opts():
    d = _clash()
    members = d.get("all") or d.get("outbounds") or []
    opts = [m for m in members if m in ("auto", "pol1", "pol2", "pol3", "pol4")]
    return d.get("now"), (opts or ["auto"])


def admin(*args):
    r = subprocess.run(ADMIN + list(args), capture_output=True, text=True)
    return r.returncode == 0 and "RESULT OK" in r.stdout, (r.stdout + r.stderr)


def is_authed():
    return not TOTP or time.time() < _authed_until


def _ok_chat(update: Update):
    return update.effective_chat and update.effective_chat.id == CHAT_ID


# ---------- хендлеры ----------
async def guard(update: Update):
    if not _ok_chat(update):
        if update.message:
            await update.message.reply_text("⛔ доступ только владельцу")
        return False
    return True


async def cmd_start(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    if not await guard(update): return
    await update.message.reply_text(
        f"vpncascade · {LABEL}\n"
        "/status — состояние каскада\n"
        "/exit — переключить выход\n"
        "/users /adduser <имя> /link <имя>\n"
        "/legs — ноги прыжка\n"
        "/auth <код> — разблокировать мутации (2FA)")


async def cmd_status(update: Update, ctx):
    if not await guard(update): return
    try:
        d = json.load(open(MON_FILE))
    except Exception:
        await update.message.reply_text("монитор ещё не собрал данные (vc-mon)"); return
    sm = d.get("summary", {})
    lines = [sm.get("text", "?")]
    for n in d.get("nodes", []):
        mark = {"up": "🟢", "degraded": "🟡", "down": "🔴"}.get(n.get("state"), "⚪")
        lines.append(f"{mark} {n.get('label')}: {n.get('note') or n.get('state')}")
    if d.get("exit_mode"):
        lines.append(f"выход: {d['exit_mode']}")
    await update.message.reply_text("\n".join(lines))


async def cmd_exit(update: Update, ctx):
    if not await guard(update): return
    try:
        now, opts = hop_now_opts()
    except Exception as e:
        await update.message.reply_text(f"clash недоступен: {e}"); return
    lbl = {"auto": "🔄 Авто", "pol1": "Выход 1", "pol2": "Выход 2"}
    kb = [[InlineKeyboardButton(("✅ " if o == now else "") + lbl.get(o, o), callback_data="exit:" + o)] for o in opts]
    await update.message.reply_text(f"Текущий выход: {now}", reply_markup=InlineKeyboardMarkup(kb))


async def cb_exit(update: Update, ctx):
    q = update.callback_query
    if not _ok_chat(update):
        await q.answer("⛔"); return
    if not is_authed():
        await q.answer("нужен /auth <код>", show_alert=True); return
    name = q.data.split(":", 1)[1]
    try:
        _clash("PUT", {"name": name})
        now, _ = hop_now_opts()
        await q.answer("переключено")
        await q.edit_message_text(f"✅ выход: {now}")
    except Exception as e:
        await q.answer("ошибка", show_alert=True)
        await q.edit_message_text(f"🔴 {e}")


async def cmd_users(update: Update, ctx):
    if not await guard(update): return
    ok, out = admin("user-list")
    await update.message.reply_text(out.replace("RESULT OK", "").strip() or "нет пользователей")


async def cmd_link(update: Update, ctx):
    if not await guard(update): return
    if not ctx.args:
        await update.message.reply_text("использование: /link <имя>"); return
    ok, out = admin("user-link", ctx.args[0])
    body = out.replace("RESULT OK", "").strip() or "нет ссылок"
    m = await update.message.reply_text(body)
    _schedule_delete(ctx, m)


async def cmd_adduser(update: Update, ctx):
    if not await guard(update): return
    if not is_authed():
        await update.message.reply_text("нужен /auth <код> (2FA)"); return
    if not ctx.args:
        await update.message.reply_text("использование: /adduser <имя> [proto|all]"); return
    ok, out = admin("user-add", *ctx.args)
    body = out.replace("RESULT OK", "").strip()
    m = await update.message.reply_text(("✅ " if ok else "🔴 ") + (body or "готово"))
    if ok:
        _schedule_delete(ctx, m)


async def cmd_legs(update: Update, ctx):
    if not await guard(update): return
    ok, out = admin("leg-list")
    lines = [l for l in out.splitlines() if l and "RESULT" not in l]
    kb = []
    for l in lines:
        en = l.startswith("✅"); tag = l.split()[-1]
        kb.append([InlineKeyboardButton(l, callback_data=("leg:disable:" if en else "leg:enable:") + tag)])
    await update.message.reply_text("Ноги прыжка (нажми — переключить):",
                                    reply_markup=InlineKeyboardMarkup(kb) if kb else None)


async def cb_leg(update: Update, ctx):
    q = update.callback_query
    if not _ok_chat(update):
        await q.answer("⛔"); return
    if not is_authed():
        await q.answer("нужен /auth <код>", show_alert=True); return
    _, action, tag = q.data.split(":", 2)
    ok, out = admin("leg-" + action, tag)
    await q.answer("ок" if ok else "ошибка", show_alert=not ok)
    ok2, lst = admin("leg-list")
    lines = [l for l in lst.splitlines() if l and "RESULT" not in l]
    kb = []
    for l in lines:
        en = l.startswith("✅"); t = l.split()[-1]
        kb.append([InlineKeyboardButton(l, callback_data=("leg:disable:" if en else "leg:enable:") + t)])
    try:
        await q.edit_message_reply_markup(InlineKeyboardMarkup(kb))
    except Exception:
        pass


async def cmd_auth(update: Update, ctx):
    if not await guard(update): return
    global _authed_until
    if not TOTP:
        _authed_until = time.time() + AUTH_TTL
        await update.message.reply_text("2FA не настроена — мутации и так открыты"); return
    if not ctx.args or not pyotp.TOTP(TOTP).verify(ctx.args[0].strip(), valid_window=1):
        await update.message.reply_text("🔴 неверный код"); return
    _authed_until = time.time() + AUTH_TTL
    await update.message.reply_text(f"✅ мутации разблокированы на {AUTH_TTL // 60} мин")


def _schedule_delete(ctx, msg):
    if CRED_TTL <= 0 or not ctx.job_queue:
        return
    ctx.job_queue.run_once(lambda c: c.bot.delete_message(msg.chat_id, msg.message_id),
                           CRED_TTL, name=f"del-{msg.message_id}")


def main():
    b = Application.builder().token(TOKEN)
    if PROXY:
        b = b.proxy(PROXY).get_updates_proxy(PROXY)
    app = b.build()
    app.add_handler(CommandHandler("start", cmd_start))
    app.add_handler(CommandHandler("status", cmd_status))
    app.add_handler(CommandHandler("exit", cmd_exit))
    app.add_handler(CommandHandler("users", cmd_users))
    app.add_handler(CommandHandler("adduser", cmd_adduser))
    app.add_handler(CommandHandler("link", cmd_link))
    app.add_handler(CommandHandler("legs", cmd_legs))
    app.add_handler(CommandHandler("auth", cmd_auth))
    app.add_handler(CallbackQueryHandler(cb_exit, pattern=r"^exit:"))
    app.add_handler(CallbackQueryHandler(cb_leg, pattern=r"^leg:"))
    app.run_polling(allowed_updates=Update.ALL_TYPES)


if __name__ == "__main__":
    main()
