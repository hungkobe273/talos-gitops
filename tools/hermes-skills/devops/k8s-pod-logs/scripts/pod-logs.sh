#!/usr/bin/env bash
# Read the logs of one pod for an LLM agent, redacted: every IPv4/IPv6 address, MAC, e-mail,
# URL host, credential in a URL, bearer/basic token, key=value secret, JWT, key prefix and long blob.
# Usage: pod-logs.sh <namespace> <pod-or-prefix> [-c container] [--since 30m] [--grep regex] [--previous] [--tail N]
# A prefix (Deployment/StatefulSet name) reads every matching pod, Running first, at most 3, one block each.
# Read-only: only `kubectl get pods` and `kubectl logs`. Prints at most ~50 lines in all, 220 chars each;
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
"$PY" - "$TMP/pods.json" "$want" >"$TMP/pick.txt" <<'PY'
import json, sys
items = json.load(open(sys.argv[1]))["items"]; w = sys.argv[2]
by = {p["metadata"]["name"]: p for p in items}
# Exact pod name, else every pod starting with the prefix (a Deployment/StatefulSet name),
# Running pods first, at most 3, so one call covers all replicas.
phase = lambda n: by[n].get("status", {}).get("phase")
# Succeeded (Completed) pods only when nothing else matches: their logs are old.
match = [n for n in by if n.startswith(w)]
match = [n for n in match if phase(n) != "Succeeded"] or match
names = [w] if w in by else sorted(match,
                                   key=lambda n: (by[n].get("status", {}).get("phase") != "Running", n))
for n in names[:3]:
    print(n, ",".join(c["name"] for c in by[n]["spec"]["containers"]))
if len(names) > 3:
    print("+", len(names) - 3)
PY
if [ ! -s "$TMP/pick.txt" ]; then echo "POD: no pod named or starting with '$want' in namespace $ns"; exit 2; fi
npods=$(grep -vc '^+ ' "$TMP/pick.txt")
maxg=$((45 / npods))
window=$([ "$prev" = 1 ] && echo previous || echo "since $since")

cat >"$TMP/fmt.py" <<'PY'
import json, re, sys, datetime as dt
f, ns, pod, cont, window, flt, maxg, pods_json = sys.argv[1:9]
maxg = int(maxg)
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
    (re.compile(r"\b(sk-[A-Za-z0-9-]{10,}|gh[pousr]_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{10,}|hvs\.[A-Za-z0-9_-]{10,}|AKIA[A-Z0-9]{12,}|AIza[A-Za-z0-9_-]{20,}|AQ\.[A-Za-z0-9_-]{20,}|xox[abp]-[A-Za-z0-9-]{10,})"), "<KEY>"),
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
# Error-like lines first (newest two thirds of the budget), then the newest normal lines.
pick = errs[-max(1, maxg * 2 // 3):]
n_rest = maxg - len(pick)
pick = sorted(pick + (rest[-n_rest:] if n_rest > 0 else []), key=lambda g: g[2])
utc = dt.datetime.now(dt.timezone.utc)
vn = utc + dt.timedelta(hours=7)
def ago(sec):
    sec = int(sec); return f"{sec // 3600}h{sec % 3600 // 60:02d}m" if sec >= 3600 else f"{sec // 60}m"
started = "unknown"
try:
    p = next(x for x in json.load(open(pods_json))["items"] if x["metadata"]["name"] == pod)
    st = next(c for c in p["status"]["containerStatuses"] if c["name"] == cont)
    run = (st.get("state") or {}).get("running") or {}
    if run.get("startedAt"):
        t0 = dt.datetime.fromisoformat(run["startedAt"].replace("Z", "+00:00"))
        started = f"{t0:%H:%M} UTC ({t0 + dt.timedelta(hours=7):%H:%M} VN), {ago((utc - t0).total_seconds())} ago, restarts={st.get('restartCount', 0)}"
    else:
        started = f"not running ({next(iter((st.get('state') or {'?': 0})))}), restarts={st.get('restartCount', 0)}"
except (StopIteration, KeyError, ValueError, OSError):
    pass
print(f"POD LOGS {ns}/{pod} container={cont} ({window}{', filter on' if flt else ''})")
print(f"NOW: {utc:%H:%M} UTC ({vn:%H:%M} VN). CONTAINER STARTED: {started}")
print(f"LINES: {total} read, {len(rows)} after filter, {len(groups)} distinct, {sum(g[0] for g in errs)} error-like; showing {len(pick)} (times UTC, redacted)")
for c, first, last, s in pick:
    s = re.sub(r"\s+", " ", s)
    s = s if len(s) <= 220 else s[:219] + "~"
    when = last[11:19] if c == 1 else f"{first[11:19]}..{last[11:19]} {c}x"
    print(f"  {when} {s}")
if not rows:
    print("  (no lines)")
PY

rc=0
while read -r pod containers; do
  if [ "$pod" = + ]; then echo "MORE: $containers other pod(s) start with '$want'; name one pod to read it"; continue; fi
  c=${cont:-${containers%%,*}}
  case ",$containers," in *",$c,"*) ;; *) echo "CONTAINER: '$c' not in pod $pod (containers: $containers)"; rc=2; continue ;; esac
  args=(logs -n "$ns" "$pod" -c "$c" --tail="$tail" --timestamps)
  [ "$prev" = 1 ] && args+=(--previous) || args+=(--since="$since")
  if ! k "${args[@]}" >"$TMP/log.txt" </dev/null; then
    echo "LOGS $pod: kubectl logs failed ($(head -c 160 "$TMP/err" | tr '\n' ' '))"; rc=2; continue
  fi
  "$PY" "$TMP/fmt.py" "$TMP/log.txt" "$ns" "$pod" "$c" "$window" "$grep" "$maxg" "$TMP/pods.json" </dev/null
done <"$TMP/pick.txt"
exit $rc
