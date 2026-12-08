#!/usr/bin/env python3
"""k8s-action-approver (04/12/2026, docs/de-xuat-hermes-hanh-dong.md).

Hermes (read-only) drops a request file into INBOX. This service checks it against a fixed list of
actions, posts it to the Telegram group with Approve / Deny buttons, and runs the one matching kubectl
command with the hermes-actor ServiceAccount only after a listed approver presses Approve.
Hermes never holds the write token and never chooses the command line.

Python stdlib only. Runs as user k8s-action (systemd unit k8s-action-approver.service).
Credentials (systemd LoadCredential): telegram-bot-token, kubeconfig.
Environment: TG_CHAT_ID, APPROVERS (comma-separated Telegram user ids), ALLOWED_NS (comma-separated).
"""
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone

BASE = os.environ.get("K8S_ACTION_DIR", "/var/lib/k8s-action")
INBOX = os.path.join(BASE, "inbox")
STATUS = os.path.join(BASE, "status")
AUDIT = os.path.join(BASE, "audit.log")
CRED = os.environ.get("CREDENTIALS_DIRECTORY", "/etc/k8s-action")
CHAT_ID = int(os.environ["TG_CHAT_ID"])
# "*" = any member of the group (04/12: Hung chose open approval). Otherwise Telegram user ids.
_appr = [x.strip() for x in os.environ.get("APPROVERS", "").split(",") if x.strip()]
ANY_MEMBER = "*" in _appr
APPROVERS = {int(x) for x in _appr if x != "*"}
ALLOWED_NS = {x.strip() for x in os.environ.get("ALLOWED_NS", "demo").split(",") if x.strip()}
EXPIRE_SEC = int(os.environ.get("EXPIRE_SEC", "600"))
DRY_RUN = os.environ.get("DRY_RUN") == "1"

ACTIONS = {
    "restart": "Khởi động lại",
    "delete-pod": "Xoá pod lỗi",
    "run-cronjob": "Chạy lại CronJob ngay",
}
NAME_RE = re.compile(r"^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$")
ID_RE = re.compile(r"^[a-f0-9]{8,32}$")
BAD_POD_REASONS = {"CrashLoopBackOff", "ImagePullBackOff", "ErrImagePull", "Error", "CreateContainerConfigError"}

TOKEN = open(os.path.join(CRED, "telegram-bot-token")).read().strip()
KUBECONFIG = os.path.join(CRED, "kubeconfig")
API = "https://api.telegram.org/bot" + TOKEN + "/"

pending = {}  # id -> request dict (with message_id, posted_at)


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log(event, **kw):
    rec = {"ts": now_iso(), "event": event, **kw}
    line = json.dumps(rec, ensure_ascii=False)
    print(line, flush=True)
    with open(AUDIT, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def write_status(rid, state, detail=""):
    tmp = os.path.join(STATUS, "." + rid)
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"id": rid, "state": state, "detail": detail, "ts": now_iso()}, f, ensure_ascii=False)
    os.chmod(tmp, 0o640)
    os.replace(tmp, os.path.join(STATUS, rid + ".json"))


def tg(method, **params):
    data = urllib.parse.urlencode({k: (json.dumps(v) if isinstance(v, (dict, list)) else v)
                                   for k, v in params.items()}).encode()
    try:
        with urllib.request.urlopen(API + method, data=data, timeout=40) as r:
            body = json.load(r)
    except urllib.error.HTTPError as e:
        try:
            body = json.load(e)
        except ValueError:  # e.g. an HTML 502 page
            print(f"telegram {method}: HTTP {e.code}", file=sys.stderr, flush=True)
            return None
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as e:
        print(f"telegram {method}: {e.__class__.__name__}", file=sys.stderr, flush=True)
        return None
    if not body.get("ok"):
        print(f"telegram {method}: {body.get('description')}", file=sys.stderr, flush=True)
        return None
    return body.get("result")


def kubectl(*args, timeout=30):
    try:
        p = subprocess.run(["kubectl", "--kubeconfig", KUBECONFIG, "--request-timeout=20s", *args],
                           capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return 124, f"kubectl timed out after {timeout}s"
    return p.returncode, (p.stdout + p.stderr).strip()


def get_json(ns, kind, name):
    rc, out = kubectl("-n", ns, "get", kind, name, "-o", "json")
    return json.loads(out) if rc == 0 else None


def plan(req):
    """Return (argv, description) for a valid request, or raise ValueError with the reason."""
    action, ns, name = req["action"], req["ns"], req["name"]
    if action == "restart":
        if get_json(ns, "rollouts.argoproj.io", name) is not None:
            ts = now_iso()
            return (["-n", ns, "patch", "rollouts.argoproj.io", name, "--type", "merge",
                     "-p", json.dumps({"spec": {"restartAt": ts}})], f"Rollout {ns}/{name}")
        if get_json(ns, "deployment", name) is not None:
            return (["-n", ns, "rollout", "restart", "deployment/" + name], f"Deployment {ns}/{name}")
        sts = get_json(ns, "statefulset", name)
        if sts is not None:
            desc = f"StatefulSet {ns}/{name}"
            if (sts.get("spec") or {}).get("replicas", 1) <= 1:
                desc += " (1 bản sao: dịch vụ gián đoạn trong lúc khởi động lại)"
            return (["-n", ns, "rollout", "restart", "statefulset/" + name], desc)
        raise ValueError(f"không có Rollout, Deployment hay StatefulSet {ns}/{name}")
    if action == "delete-pod":
        pod = get_json(ns, "pod", name)
        if pod is None:
            raise ValueError(f"không có pod {ns}/{name}")
        phase = pod.get("status", {}).get("phase", "")
        reasons = {s.get("state", {}).get("waiting", {}).get("reason", "")
                   for s in pod.get("status", {}).get("containerStatuses", []) or []}
        if phase not in ("Failed", "Succeeded") and not (reasons & BAD_POD_REASONS):
            raise ValueError(f"pod {name} đang {phase}, không lỗi: không xoá")
        return (["-n", ns, "delete", "pod", name, "--wait=false"], f"pod {ns}/{name} ({phase} {','.join(sorted(r for r in reasons if r))})")
    if action == "run-cronjob":
        if get_json(ns, "cronjob", name) is None:
            raise ValueError(f"không có CronJob {ns}/{name}")
        job = (name[:40] + "-manual-" + datetime.now().strftime("%H%M%S")).strip("-")
        return (["-n", ns, "create", "job", job, "--from=cronjob/" + name], f"CronJob {ns}/{name} -> job {job}")
    raise ValueError("hành động không có trong danh sách")


def read_request(path):
    # 08/12 audit: hermes can put anything in the inbox. Open without following symlinks and
    # without blocking (FIFO), accept only a regular file, read at most 2 KiB.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError("không phải file thường")
        if st.st_size > 2048:
            raise ValueError("file quá lớn")
        data = os.read(fd, 2049)
    finally:
        os.close(fd)
    if len(data) > 2048:
        raise ValueError("file quá lớn")
    r = json.loads(data.decode("utf-8"))
    if not isinstance(r, dict):
        raise ValueError("nội dung không phải object JSON")
    rid = os.path.basename(path)[:-5]
    if not ID_RE.match(rid):
        raise ValueError("id không hợp lệ")
    req = {"id": rid,
           "action": str(r.get("action", "")),
           "ns": str(r.get("ns", "")),
           "name": str(r.get("name", "")),
           "reason": re.sub(r"[\x00-\x1f\x7f]", " ", str(r.get("reason", "")))[:300].strip()}
    # Reply anchor: the asker's message, only if it was sent in our group.
    src_msg, src_chat = str(r.get("src_msg", "")), str(r.get("src_chat", ""))
    req["reply_to"] = int(src_msg) if src_msg.isdigit() and src_chat == str(CHAT_ID) else None
    # Shape only (no ids) so the audit log shows why a reply anchor was not used.
    req["src"] = ("msg=" + ("num" if src_msg.isdigit() else ("empty" if not src_msg else "other")) +
                  " chat=" + ("match" if src_chat == str(CHAT_ID) else ("empty" if not src_chat else "other")))
    if req["action"] not in ACTIONS:
        raise ValueError("hành động không có trong danh sách: " + req["action"][:40])
    if req["ns"] not in ALLOWED_NS:
        raise ValueError("namespace không được phép: " + req["ns"][:63])
    if not NAME_RE.match(req["name"]):
        raise ValueError("tên không hợp lệ")
    return req


def drop(path):
    """Remove an inbox entry of any type; never raise (a crash here cancels every pending approval)."""
    try:
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path, ignore_errors=True)
        else:
            os.unlink(path)
    except OSError as e:
        log("drop_failed", name=os.path.basename(path)[:80], err=str(e)[:120])


def scan_inbox():
    for fn in sorted(os.listdir(INBOX)):
        if fn.startswith(".") or not fn.endswith(".json"):
            continue
        path = os.path.join(INBOX, fn)
        rid = fn[:-5]
        try:
            req = read_request(path)
            argv, what = plan(req)
        except Exception as e:  # noqa: BLE001 - every bad request is refused and logged
            log("rejected", id=rid[:40], reason=str(e)[:200])
            if ID_RE.match(rid):
                write_status(rid, "rejected", str(e)[:200])
            drop(path)
            continue
        drop(path)
        if DRY_RUN:
            log("dry_run", id=rid, argv=argv)
            write_status(rid, "dry_run", " ".join(argv))
            continue
        text = (f"Yêu cầu từ Hermes ({rid})\n"
                f"{ACTIONS[req['action']]}: {what}\n"
                f"Lý do: {req['reason'] or '(không ghi)'}\n"
                f"Lệnh: kubectl {' '.join(argv)}\n"
                f"Hết hạn sau {EXPIRE_SEC // 60} phút.")
        extra = {}
        if req["reply_to"]:
            extra["reply_parameters"] = {"message_id": req["reply_to"], "allow_sending_without_reply": True}
        msg = tg("sendMessage", chat_id=CHAT_ID, text=text, reply_markup={"inline_keyboard": [[
            {"text": "Duyệt", "callback_data": "ok:" + rid},
            {"text": "Từ chối", "callback_data": "no:" + rid}]]}, **extra)
        if not msg:
            log("post_failed", id=rid)
            write_status(rid, "error", "không gửi được tin Telegram")
            continue
        req.update(argv=argv, what=what, text=text, message_id=msg["message_id"], posted_at=time.time())
        pending[rid] = req
        log("posted", id=rid, action=req["action"], ns=req["ns"], name=req["name"], reason=req["reason"], src=req["src"], reply_to=req["reply_to"], message_id=msg["message_id"], replied="reply_to_message" in msg)
        write_status(rid, "pending", "chờ duyệt trong group")


def finish(req, footer):
    tg("editMessageText", chat_id=CHAT_ID, message_id=req["message_id"], text=req["text"] + "\n\n" + footer)


def on_callback(cb):
    data = cb.get("data", "")
    user = cb.get("from", {})
    chat = cb.get("message", {}).get("chat", {}).get("id")
    who = user.get("username") or user.get("first_name") or str(user.get("id"))
    verb, _, rid = data.partition(":")
    req = pending.get(rid)
    if chat != CHAT_ID or req is None or verb not in ("ok", "no"):
        tg("answerCallbackQuery", callback_query_id=cb["id"], text="Yêu cầu không còn hiệu lực")
        if chat == CHAT_ID and cb.get("message", {}).get("message_id"):  # drop stale buttons
            tg("editMessageReplyMarkup", chat_id=CHAT_ID, message_id=cb["message"]["message_id"],
               reply_markup={"inline_keyboard": []})
        return
    if not ANY_MEMBER and user.get("id") not in APPROVERS:
        log("not_allowed", id=rid, user_id=user.get("id"), user=who)
        tg("answerCallbackQuery", callback_query_id=cb["id"], text="Bạn không có quyền duyệt")
        return
    del pending[rid]
    if verb == "no":
        tg("answerCallbackQuery", callback_query_id=cb["id"], text="Đã từ chối")
        log("denied", id=rid, by=who, by_id=user.get("id"))
        write_status(rid, "denied", f"{who} từ chối")
        finish(req, f"Từ chối bởi {who}.")
        return
    tg("answerCallbackQuery", callback_query_id=cb["id"], text="Đang chạy")
    # Check again now: up to EXPIRE_SEC passed since posting (a StatefulSet pod keeps its name
    # and may be healthy again). Run the freshly planned command, refuse if no longer valid.
    try:
        argv, _ = plan(req)
    except Exception as e:  # noqa: BLE001
        log("stale", id=rid, by=who, by_id=user.get("id"), reason=str(e)[:200])
        write_status(rid, "rejected", "lúc duyệt: " + str(e)[:200])
        finish(req, f"Duyệt bởi {who} nhưng không chạy: {str(e)[:200]}")
        return
    req["argv"] = argv
    rc, out = kubectl(*req["argv"])
    out = out[-500:]
    log("executed", id=rid, by=who, by_id=user.get("id"), argv=req["argv"], rc=rc, output=out)
    state = "done" if rc == 0 else "failed"
    write_status(rid, state, out)
    finish(req, f"Duyệt bởi {who}. Kết quả ({'xong' if rc == 0 else 'lỗi'}):\n{out}")


def expire():
    for rid, req in list(pending.items()):
        if time.time() - req["posted_at"] > EXPIRE_SEC:
            del pending[rid]
            log("expired", id=rid)
            write_status(rid, "expired", "quá hạn, không ai duyệt")
            finish(req, "Hết hạn, không chạy.")


def close_orphans():
    """Requests left pending by a previous run can no longer be approved: mark them expired."""
    for fn in os.listdir(STATUS):
        if not fn.endswith(".json"):
            continue
        try:
            with open(os.path.join(STATUS, fn), encoding="utf-8") as f:
                st = json.load(f)
        except (OSError, ValueError):
            continue
        if st.get("state") == "pending":
            write_status(fn[:-5], "expired", "approver khởi động lại, yêu cầu bị huỷ")
            log("orphan_expired", id=fn[:-5])


def main():
    if not APPROVERS and not ANY_MEMBER:
        sys.exit("APPROVERS is empty")
    log("start", chat=CHAT_ID, approvers="*" if ANY_MEMBER else sorted(APPROVERS), ns=sorted(ALLOWED_NS), dry_run=DRY_RUN)
    close_orphans()
    # Drop button presses queued while the service was down: those requests are gone.
    offset = None
    old = tg("getUpdates", timeout=0, allowed_updates=["callback_query"])
    if old:
        offset = old[-1]["update_id"] + 1
    while True:
        scan_inbox()
        expire()
        params = {"timeout": 5 if pending else 2, "allowed_updates": ["callback_query"]}
        if offset is not None:
            params["offset"] = offset
        updates = tg("getUpdates", **params)
        if updates is None:
            time.sleep(5)
            continue
        for u in updates:
            offset = u["update_id"] + 1
            if "callback_query" in u:
                try:
                    on_callback(u["callback_query"])
                except Exception as e:  # noqa: BLE001 - one bad update must not stop the service
                    log("callback_error", error=str(e)[:200])


if __name__ == "__main__":
    main()
