#!/usr/bin/env bash
# Read the logs of one pod for an LLM agent, redacted: every IPv4/IPv6 address, MAC, e-mail,
# URL host, credential in a URL, bearer/basic token, key=value secret, JWT, key prefix and long blob.
# Usage: pod-logs.sh <namespace> <pod-or-prefix> [-c container] [--since 30m] [--grep regex] [--previous] [--tail N]
# Read-only: only `kubectl get pods` and `kubectl logs`. Prints at most ~50 lines, 220 chars each;
# identical lines (after redaction, ignoring time stamps and numbers) are folded into "Nx".
# Exit: 0 printed, 2 bad arguments, API unreachable or pod not found.
# KUBECONFIG must point at the hermes-readonly kubeconfig (platform/hermes) or any read-only one.
set -uo pipefail
usage() { echo "usage: pod-logs.sh <namespace> <pod-or-prefix> [-c container] [--since 30m] [--grep regex] [--previous] [--tail N]"; exit 2; }
ns=${1:-}; want=${2:-}; [ -n "$ns" ] && [ -n "$want" ] || usage; shift 2
case "$ns$want" in *[!a-z0-9.-]*) echo "invalid namespace or pod name"; exit 2 ;; esac
cont=""; since="1h"; grep=""; prev=0; tail=300
while [ $# -gt 0 ]; do
  case "$1" in
    -c|--container) cont=${2:-}; shift 2 ;;
    --since) since=${2:-}; shift 2 ;;
    --grep) grep=${2:-}; shift 2 ;;
    --previous) prev=1; shift ;;
    --tail) tail=${2:-}; shift 2 ;;
    *) usage ;;
  esac
done
case "$cont" in *[!a-z0-9-]*) echo "invalid container name"; exit 2 ;; esac
case "$since" in [0-9]*[smh]) case "${since%?}" in *[!0-9]*) echo "--since like 30m, 2h"; exit 2 ;; esac ;; *) echo "--since like 30m, 2h"; exit 2 ;; esac
case "$tail" in ''|*[!0-9]*) echo "--tail must be a number"; exit 2 ;; esac
[ "$tail" -le 2000 ] || tail=2000
# The filter is a plain word list or simple regex: no backrefs, no nested quantifiers.
if [ ${#grep} -gt 80 ] || printf '%s' "$grep" | grep -q '[^A-Za-z0-9 _.|:/=-]'; then echo "--grep: letters, digits, space and _ . | : / = - only, max 80 chars"; exit 2; fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
k() { kubectl --request-timeout=20s "$@" 2>"$TMP/err"; }
if ! k get pods -n "$ns" -o json >"$TMP/pods.json"; then echo "API: UNREACHABLE or namespace $ns not readable"; exit 2; fi
# System python on purpose: inside Hermes, `python3` on PATH is Hermes' own venv.
PY=/usr/bin/python3; [ -x "$PY" ] || PY=python3
read -r pod containers < <("$PY" - "$TMP/pods.json" "$want" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))["items"]; w = sys.argv[2]
by = {p["metadata"]["name"]: p for p in items}
name = w if w in by else next((n for n in sorted(by) if n.startswith(w)), "")
cs = [c["name"] for c in by[name]["spec"]["containers"]] if name else []
print(name, ",".join(cs))
PY
)
if [ -z "${pod:-}" ]; then echo "POD: no pod named or starting with '$want' in namespace $ns"; exit 2; fi
[ -n "$cont" ] || cont=${containers%%,*}
case ",$containers," in *",$cont,"*) ;; *) echo "CONTAINER: '$cont' not in pod $pod (containers: $containers)"; exit 2 ;; esac

args=(logs -n "$ns" "$pod" -c "$cont" --tail="$tail" --timestamps)
[ "$prev" = 1 ] && args+=(--previous) || args+=(--since="$since")
if ! k "${args[@]}" >"$TMP/log.txt"; then
  echo "LOGS: kubectl logs failed ($(head -c 160 "$TMP/err" | tr '\n' ' '))"; exit 2
fi

"$PY" - "$TMP/log.txt" "$ns" "$pod" "$cont" "$([ "$prev" = 1 ] && echo previous || echo "since $since")" "$grep" <<'PY'
import json, re, sys, datetime as dt
f, ns, pod, cont, window, flt = sys.argv[1:7]
RED = [
    (re.compile(r"-----BEGIN [A-Z ]+-----.*?(-----END [A-Z ]+-----|$)"), "<PEM>"),
    (re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://)[^/\s:@]+:[^@\s/]+@"), r"\1<CRED>@"),
    (re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://)\[?[^/\s:\]]+\]?(:\d+)?"), r"\1<host>\2"),
    (re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+"), "<email>"),
    (re.compile(r"\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b", re.I), "<mac>"),
    (re.compile(r"(?<![\w.])(?:\d{1,3}\.){3}\d{1,3}(?:/\d{1,2})?(?![\w.])"), "<ip>"),
    (re.compile(r"(?<![\w:])(?:[0-9a-f]{1,4}:){3,7}(?::|[0-9a-f]{1,4})(?:/\d{1,3})?(?![\w:])", re.I), "<ip6>"),
    # compressed form (fe80::1, fd00:10:244::1a, ::1); "std::x" is not matched because a word char precedes it
    (re.compile(r"(?i)(?<![\w:])(?=[0-9a-f:]*[0-9a-f])(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4})*)?::(?:[0-9a-f]{1,4}(?::[0-9a-f]{1,4})*)?(?:/\d{1,3})?(?![\w:])"), "<ip6>"),
    (re.compile(r"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{8,}"), r"\1 <REDACTED>"),
    (re.compile(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]*"), "<JWT>"),
    (re.compile(r"(?i)((?:pass(?:word|wd)?|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credentials?|authorization|auth|cookie)[\"']?\s*[:=]\s*)[\"']?[^\s\"',;}&]+"), r"\1<REDACTED>"),
    (re.compile(r"\b(sk-[A-Za-z0-9-]{10,}|gh[pousr]_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{10,}|hvs\.[A-Za-z0-9_-]{10,}|AKIA[A-Z0-9]{12,}|AIza[A-Za-z0-9_-]{20,}|xox[abp]-[A-Za-z0-9-]{10,})"), "<KEY>"),
    (re.compile(r"\b(?=[A-Za-z0-9+/_-]*\d)(?=[A-Za-z0-9+/_-]*[A-Za-z])[A-Za-z0-9+/_-]{32,}={0,2}"), "<BLOB>"),
]
def red(s):
    for rx, rep in RED:
        s = rx.sub(rep, s)
    return s
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
OWN_TS = re.compile(r"^\d{4}-\d\d-\d\d[T ][\d:.,]+(Z|[+-]\d\d:?\d\d)?\s+")  # the app's own time stamp, kubectl adds one
def compact(s):
    s = OWN_TS.sub("", ANSI.sub("", s).strip())
    s = re.sub(r"^([IWEF])\d{4} [\d:.]+\s+\d+ ", r"\1 ", s)  # klog prefix: I1203 01:40:34.65 1 -> I
    if s.startswith("{"):
        try:
            j = json.loads(s)
            g = lambda *ks: next((str(j[k]) for k in ks if k in j and j[k] not in (None, "")), "")
            s = " ".join(x for x in (g("level", "lvl", "severity"), g("loggerName", "logger", "caller").split(".")[-1],
                                     g("message", "msg"), g("error", "err")) if x) or s
        except ValueError:
            pass
    return s
KEY = [re.compile(r"\d{4}-\d\d-\d\d[T ][\d:.,]+Z?|\b\d\d:\d\d:\d\d([.,]\d+)?\b"), re.compile(r"\d+")]
def key(s):
    for rx in KEY:
        s = rx.sub("N", s)
    return s

rows = []  # (time, redacted line)
for raw in open(f, errors="replace").read().splitlines():
    if not raw.strip():
        continue
    ts, _, msg = raw.partition(" ")
    rows.append((ts[:19].replace("T", " "), red(compact(msg))))
total = len(rows)
# Filter after redaction, so a filter on an address cannot be used to confirm the hidden value.
if flt:
    rx = re.compile(flt, re.I)  # shell side allows only letters, digits, space and _ . | : / = -
    rows = [r for r in rows if rx.search(r[1])]
errlike = re.compile(r"(?i)\b(error|err|fatal|panic|exception|fail(ed|ure)?|denied|refused|timeout|timed out|oom|unavailable|warn(ing)?)\b")

groups = {}  # fold repeats: key -> [count, first, last, sample]
for t, s in rows:
    g = groups.setdefault(key(s), [0, t, t, s])
    g[0] += 1; g[2] = t
order = sorted(groups.values(), key=lambda g: g[2])
errs = [g for g in order if errlike.search(g[3])]
rest = [g for g in order if not errlike.search(g[3])]
# Error-like lines first (newest 30), then the newest normal lines, 45 groups in all.
pick = errs[-30:]
pick = sorted(pick + rest[-(45 - len(pick)):], key=lambda g: g[2])
now = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
print(f"POD LOGS {now} {ns}/{pod} container={cont} ({window}{', filter on' if flt else ''})")
print(f"LINES: {total} read, {len(rows)} after filter, {len(groups)} distinct, {sum(g[0] for g in errs)} error-like; showing {len(pick)} (times UTC, redacted)")
for c, first, last, s in pick:
    s = re.sub(r"\s+", " ", s)
    s = s if len(s) <= 220 else s[:219] + "~"
    when = last[11:19] if c == 1 else f"{first[11:19]}..{last[11:19]} {c}x"
    print(f"  {when} {s}")
if not rows:
    print("  (no lines)")
PY
