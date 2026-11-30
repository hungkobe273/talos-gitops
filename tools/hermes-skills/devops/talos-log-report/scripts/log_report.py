"""Daily log report of the talos-kvm cluster from VictoriaLogs, at most ~40 lines. Read-only.

Queries VictoriaLogs through the Kubernetes API service proxy (kubectl get --raw), which needs only
`services/proxy` get on observability/vl-victoria-logs-single-server (platform/hermes/rbac.yaml).
Everything printed is redacted (IP, email, URL, token-like strings) and cut to 160 characters,
because the output may be sent to a cloud LLM or a Telegram group.
Exit: 0 nothing unusual, 1 something to look at, 2 VictoriaLogs unreachable.
"""
import collections
import datetime
import json
import re
import subprocess
import sys
import urllib.parse

SVC = "/api/v1/namespaces/observability/services/vl-victoria-logs-single-server:9428/proxy/select/logsql/query"
HOURS = 24
if len(sys.argv) > 1 and sys.argv[1].isdigit():
    HOURS = max(1, min(72, int(sys.argv[1])))
NOW = f"_time:{HOURS}h"
OFFSET = HOURS + (48 if HOURS == 24 and datetime.date.today().weekday() == 0 else 0)
PREV = f"_time:{HOURS}h offset {OFFSET}h"
# Error / warning lines: words in any format (JSON, logfmt, text) plus klog prefixes E1130 / W1130.
ERR = '(~"(?i)\\b(error|fatal|panic|failed|exception)\\b" OR ~"^[EF][0-9]{4} ")'
WARN = '(~"(?i)\\b(warn|warning)\\b" OR ~"^W[0-9]{4} ")'
NS = "k8s.namespace.name"
MAXLEN = 160


def query(q, limit=None):
    url = SVC + "?query=" + urllib.parse.quote(q)
    if limit:
        url += f"&limit={limit}"
    r = subprocess.run(["kubectl", "get", "--raw", url, "--request-timeout=30s"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError((r.stderr or "kubectl failed").strip().splitlines()[-1][:120])
    return [json.loads(l) for l in r.stdout.splitlines() if l.strip()]


REDACT = [
    (re.compile(r"https?://\S+"), "<url>"),
    (re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+"), "<email>"),
    (re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?\b"), "<ip>"),
    (re.compile(r"\b[0-9a-f]{1,4}(?::[0-9a-f]{1,4}){3,7}\b|\b[0-9a-f]{1,4}::[0-9a-f:]*", re.I), "<ip6>"),
    (re.compile(r"(?i)\b(bearer|basic)\s+\S+"), r"\1 <redacted>"),
    (re.compile(r"(?i)(token|password|passwd|secret|api[_-]?key|authorization)([\"'=: ]+)\S+"), r"\1\2<redacted>"),
    (re.compile(r"\beyJ[\w-]+\.[\w-]+\.[\w-]*"), "<jwt>"),
    # Long mixed letter+digit strings (keys, tokens). Names like longhorn-system/csi-attacher stay.
    (re.compile(r"\b(?=[A-Za-z0-9+_-]*\d)(?=[A-Za-z0-9+_-]*[A-Za-z])[A-Za-z0-9+_-]{32,}={0,2}"), "<token>"),
]
# For grouping only: numbers, hex ids, times, pod name hashes vary between otherwise equal lines.
NORM = [
    (re.compile(r"^[EWIF]\d{4} [\d:.]+\s+\d+ "), ""),  # klog prefix: E1130 01:40:42.58 1
    (re.compile(r"\d{4}-\d\d-\d\dT[\d:.]+Z?|\b\d\d:\d\d:\d\d(\.\d+)?\b"), "<t>"),
    (re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", re.I), "<uuid>"),
    (re.compile(r"\b[0-9a-f]{12,}\b", re.I), "<hex>"),
    (re.compile(r"-[a-z0-9]{8,10}-[a-z0-9]{5}\b"), "-<pod>"),
    (re.compile(r"\d+"), "N"),
    (re.compile(r"\s+"), " "),
]


def redact(s):
    for rx, rep in REDACT:
        s = rx.sub(rep, s)
    return s


def pattern(msg):
    s = redact(msg)
    for rx, rep in NORM:
        s = rx.sub(rep, s)
    return s.strip()[:MAXLEN]


def cut(s, n=MAXLEN):
    s = re.sub(r"\s+", " ", s).strip()
    return s if len(s) <= n else s[: n - 3] + "..."


def counts(flt, by):
    rows = query(f"{flt} | stats by ({by}) count() n")
    return {r.get(by, "") or "-": int(r["n"]) for r in rows}


COLD_BEFORE, COLD_AFTER = 15, 15  # minutes around a node's last Ready transition


def cold_windows():
    """Cold start: [Ready - 15 min, Ready + 15 min] for every node that became Ready inside the window.
    Errors then (CSI socket not ready, failed to watch, lease lost) are start-up noise, counted apart."""
    r = subprocess.run(["kubectl", "get", "nodes", "-o", "json", "--request-timeout=20s"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        return []
    now = datetime.datetime.now(datetime.timezone.utc)
    spans = []
    for n in json.loads(r.stdout).get("items", []):
        for c in n.get("status", {}).get("conditions", []):
            if c.get("type") == "Ready" and c.get("status") == "True" and c.get("lastTransitionTime"):
                t = datetime.datetime.fromisoformat(c["lastTransitionTime"].replace("Z", "+00:00"))
                if now - t < datetime.timedelta(hours=HOURS):
                    spans.append([t - datetime.timedelta(minutes=COLD_BEFORE),
                                  t + datetime.timedelta(minutes=COLD_AFTER)])
    merged = []
    for a, b in sorted(spans):
        if merged and a <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    return merged


def tfmt(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def main():
    out, look = [], []
    try:
        total = query(f"{NOW} | stats count() n")
    except RuntimeError as e:
        print(f"VICTORIALOGS: UNREACHABLE ({redact(str(e))})")
        return 2
    total_now = int(total[0]["n"]) if total else 0
    total_prev = int((query(f"{PREV} | stats count() n") or [{"n": 0}])[0]["n"])

    # Coverage: hours that have any log line. VictoriaLogs runs on w3, so hours with w3 off are empty
    # for the whole cluster (24, 25, 28/11). Compare per hour of data, and only if the other window has data.
    def hours(flt):
        return sorted(r["_time"] for r in query(f"{flt} | stats by (_time:1h) count() n"))
    h_now, h_prev = hours(NOW), hours(PREV)
    comparable = len(h_prev) >= 3
    gaps = 0
    if h_now:
        first = datetime.datetime.fromisoformat(h_now[0].replace("Z", "+00:00"))
        last = datetime.datetime.fromisoformat(h_now[-1].replace("Z", "+00:00"))
        gaps = int((last - first).total_seconds() // 3600) + 1 - len(h_now)

    cold = cold_windows()
    in_cold = " OR ".join(f"_time:[{tfmt(a)}, {tfmt(b)})" for a, b in cold)
    not_cold = f" NOT ({in_cold})" if cold else ""
    cold_err = counts(f"{NOW} {ERR} ({in_cold})", NS) if cold else {}
    err_now, err_prev = counts(f"{NOW} {ERR}{not_cold}", NS), counts(f"{PREV} {ERR}", NS)
    warn_now, warn_prev = counts(f"{NOW} {WARN}{not_cold}", NS), counts(f"{PREV} {WARN}", NS)
    nodes = counts(NOW, "k8s.node.name")

    vn = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=7)
    then = vn - datetime.timedelta(hours=OFFSET)
    out.append(f"LOG REPORT {vn:%Y-%m-%d %H:%M} Vietnam time, last {HOURS}h; in brackets the {HOURS}h "
               f"ending {then:%a %Y-%m-%d %H:%M}")
    out.append(f"LINES {total_now} ({total_prev}); errors {sum(err_now.values())} ({sum(err_prev.values())}) outside cold start; "
               f"warnings {sum(warn_now.values())} ({sum(warn_prev.values())})")
    if cold:
        vnt = lambda t: (t + datetime.timedelta(hours=7)).strftime("%H:%M")
        top = ", ".join(f"{k} {v}" for k, v in sorted(cold_err.items(), key=lambda x: -x[1])[:3])
        out.append(f"COLD START (Vietnam time {'; '.join(f'{vnt(a)}-{vnt(b)}' for a, b in cold)}): "
                   f"{sum(cold_err.values())} errors set apart, not in the counts below ({top or 'none'})")
    out.append(f"COVERAGE {len(h_now)}h with data ({len(h_prev)}h)"
               + (f"; {gaps} empty hour(s) between first and last (VictoriaLogs or w3 down)" if gaps else "")
               + ("" if comparable else "; comparison window has almost no data, no UP/NEW marks"))
    if gaps:
        look.append(f"{gaps} hour(s) without any log line today (VictoriaLogs on w3 down?)")
    out.append("BY NODE " + ", ".join(f"{k} {v}" for k, v in sorted(nodes.items(), key=lambda x: -x[1])))
    if comparable and h_now and total_now / len(h_now) < 0.3 * total_prev / len(h_prev):
        look.append("far fewer log lines per hour than the day before (node or collector down?)")

    out.append("ERRORS BY NAMESPACE (top 8)")
    for ns, n in sorted(err_now.items(), key=lambda x: -x[1])[:8]:
        p = err_prev.get(ns, 0)
        mark = ""
        if comparable and n >= 50 and n > 3 * max(p, 1):
            mark = "  UP"
            look.append(f"errors in {ns} up {p} -> {n}")
        out.append(f"  {ns}: {n} ({p}), warn {warn_now.get(ns, 0)} ({warn_prev.get(ns, 0)}){mark}")

    # Top error patterns now vs patterns seen in the previous window.
    lines_now = query(f"{NOW} {ERR}{not_cold} | fields _msg, {NS}, k8s.container.name", limit=3000)
    lines_prev = query(f"{PREV} {ERR} | fields _msg", limit=3000)
    seen_prev = {pattern(l.get("_msg", "")) for l in lines_prev}
    pc, sample, where = collections.Counter(), {}, {}
    for l in lines_now:
        p = pattern(l.get("_msg", ""))
        pc[p] += 1
        sample.setdefault(p, l.get("_msg", ""))
        where.setdefault(p, f"{l.get(NS, '-')}/{l.get('k8s.container.name', '-')}")
    capped = " (first 3000 lines)" if len(lines_now) >= 3000 else ""
    out.append(f"TOP ERROR PATTERNS{capped}")
    for p, n in pc.most_common(10):
        new = " NEW" if comparable and p not in seen_prev else ""
        out.append(f"  {n}x {where[p]}{new}: {cut(redact(sample[p]), 110)}")
    new_pats = [p for p in pc if comparable and p not in seen_prev and pc[p] >= 5]
    if new_pats:
        look.append(f"{len(new_pats)} error pattern(s) not seen the day before (marked NEW)")

    # Pods whose log volume jumped (noisy loop) compared with the previous window.
    pod_now, pod_prev = counts(NOW, "k8s.pod.name"), counts(PREV, "k8s.pod.name")
    noisy = [(p, n, pod_prev.get(p, 0)) for p, n in pod_now.items()
             if n >= 2000 and p in pod_prev and n > 5 * max(pod_prev[p], 1)]
    out.append("NOISY PODS (5x more lines than the day before)" + ("" if noisy else ": none"))
    for p, n, prev in sorted(noisy, key=lambda x: -x[1])[:5]:
        out.append(f"  {p}: {n} ({prev})")
        look.append(f"pod {p} logs 5x more than the day before")

    head = "OK" if not look else f"CHECK {len(look)} item(s)"
    print(head)
    for i in look[:6]:
        print(f"- {cut(i)}")
    for line in out[: 40 - 1 - min(len(look), 6)]:
        print(cut(line))  # every value above was redacted where it was built
    return 1 if look else 0


if __name__ == "__main__":
    sys.exit(main())
