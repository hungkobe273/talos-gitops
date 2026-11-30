---
name: talos-log-report
description: Summarise the central logs (VictoriaLogs) of the talos-kvm cluster for the last 24 hours with one read-only script - error and warning counts by namespace compared with the day before, the most frequent error patterns, error patterns that are new, pods that suddenly log much more. Use when the user asks for a log report, "any errors today", "what happened in the logs", or after an incident.
version: 1.0.6
platforms: [linux]
metadata:
  hermes:
    tags: [logs, victorialogs, errors, daily-report, observability]
    category: devops
---
# talos-kvm log report

## When to Use
- The user asks for a log summary, today's errors, or whether something new shows up in the logs.
- After an incident or a maintenance window, to see which components logged errors.

## Procedure
Answer in the language the user wrote in. Run the script immediately, do not read files first.
1. Run `bash scripts/log-report.sh` with the terminal tool. Optional argument: hours (1-72), only if the user names a window ("last 3 hours" -> `bash scripts/log-report.sh 3`).
2. First line `OK`: answer in 2-4 sentences: total lines and errors (quote the LINES line), the namespace with most errors, the top error pattern in plain words.
3. First line `CHECK n item(s)`: list every `- ` item, then for each one the supporting lines (namespace row, pattern lines marked NEW). Explain each top pattern in one plain sentence (what component, what it failed to do). At most 3 next steps, read-only only, and only with names that appear in the output: `kubectl get pods -n <namespace from the output>`, then `kubectl logs -n <namespace> <pod> -c <container from the output> --tail=50`; the Grafana dashboard "Log tập trung"; or the `k8s-pod-triage` skill. Never invent label selectors such as `-l app=...`. VictoriaLogs itself runs in namespace `observability`, never `monitoring`.
4. First line `VICTORIALOGS: UNREACHABLE`: quote it and stop. VictoriaLogs runs on w2 (talos-iv6-z5m) since 30/11; it is down while w2 is upgraded/drained and at night when the cluster is off. Suggest the `talos-cluster-health` skill.

## Pitfalls
- Use the date from the `LOG REPORT` line; never guess the date. Times inside log lines are UTC (Vietnam time = UTC+7).
- Numbers in brackets are the comparison window: the previous 24 h, or Friday when today is Monday (the cluster is off at the weekend). A low count in brackets after a day the cluster was off is not a trend.
- Error lines are matched by words (error, failed, fatal, panic, exception) and klog prefixes (E1130 ...). A line can say "error" and still be harmless (for example "0 errors"). Do not call a component broken from a count alone.
- `COLD START` line: errors from 15 min before to 15 min after each node became Ready (CSI socket not ready, failed to watch, lease lost) are start-up noise. The script already removed them from every count and pattern below; mention the line once, do not treat it as a problem.
- `csi-snapshotter` "Failed to watch ... VolumeSnapshotClass ... could not find the requested resource": the VolumeSnapshot CRDs were missing until 30/11 (app `snapshot-crds`). In windows before 30/11 ~10:45 this was chronic noise (about 2 lines per minute). If it shows up after that, the CRDs are gone: check `kubectl get crd | grep snapshot.storage` and the Argo CD app `snapshot-crds`.
- `COVERAGE` line: hours that have any log line. Until 30/11 ~13:00 VictoriaLogs ran on w3 (GCP), so hours with w3 off or NotReady have no log of the whole cluster; since then it runs on w2. Empty hours are reported as a CHECK item. If the comparison window has almost no data, the script prints no UP/NEW marks: then say "no comparison possible", never "errors went down".
- Only the last Ready transition of each node is known, so an earlier cold start the same day (for example w3 restarted mid-morning) may not be set apart.
- Longhorn "could not find the requested resource (get pods.metrics.k8s.io / nodes.metrics.k8s.io)": the cluster had no metrics-server until 30/11 ~13:15 (chronic noise before that). After that it means metrics-server is down or starting. A velero pod logging thousands of lines while a backup runs (ItemBlock processing/finished) is normal.
- `<ip>`, `<url>`, `<email>`, `<token>`, `<redacted>` are masks put in by the script. Never try to recover the original values.
- `BY NODE ... -` are lines without a node name (cluster-level sources). Not an error.

## Verification
- Every number or pattern in the answer is quoted from the script output.
- No command other than the script was run.

## Security
- The script only reads VictoriaLogs through the Kubernetes API service proxy (RBAC: `services/proxy` get on that one service). It masks IPs, emails, URLs and token-like strings and cuts every line to 160 characters before printing.
