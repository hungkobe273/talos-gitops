---
name: k8s-pod-logs
description: Read the recent logs of one pod in the talos-kvm cluster with every IP address, host, e-mail and secret-like value redacted, repeated lines folded. Use when the user asks to see or search a pod's logs (errors in the last hour, lines about a word, the log before a restart). The kubernetes MCP tools have no log tool on purpose; use this skill instead.
version: 1.1.2
platforms: [linux]
metadata:
  hermes:
    tags: [kubernetes, pod, logs]
    category: devops
---
# Kubernetes pod logs (redacted)

## When to Use
- The user wants to read or search the logs of one pod or Deployment.
- For "why is this pod broken" use `k8s-pod-triage` first; it shows a few log lines with state and events. Use this skill when more log lines are needed.
- For the whole cluster (top errors, noisy pods) use `talos-log-report`.

## Procedure
Answer in the user's language.
1. You need a namespace and an app, Deployment or pod name. For a well-known app the namespace is usually the app name (`traefik traefik`, `keycloak keycloak`, `argocd argocd-server`). If you cannot tell, ask once with the clarify tool as free text; do not search.
2. Do not call `pods_list` or any other tool first. Run the script once right away with the terminal tool, do not read the script file:
   `bash scripts/pod-logs.sh <namespace> <app-or-pod> [-c container] [--since 30m|2h] [--grep word|other] [--previous]`
   - A name prefix reads every matching pod (all replicas, Running first, at most 3) in one call; do not run it again per pod.
   - `POD: no pod ...`: then (and only then) look up the name with one narrow `pods_list_in_namespace` call and run the script once more.
   - Default window is the last 1h. Use `--previous` for the log before the last restart.
   - `--grep` takes plain words joined by `|`, matched case-insensitive on the redacted text.
3. Summarise in at most 8 lines: what the log shows, quoting the lines that matter (with their time). Repeated lines are shown once as `first..last Nx`.
4. Then stop: one run answers the question. Do not ask a clarify question and do not run the script again unless the user asks.
   - `0 read` for every pod: say there were no log lines in that window, quote the `CONTAINER STARTED` line, and end with one short sentence that a wider `--since` (e.g. 6h) is possible. Do not list possible causes (log rotation, log level, no traffic): the output does not show them.
   - If the lines do not explain a problem, say "not clear from these lines", not a guess.

## Pitfalls
- `<ip>`, `<ip6>`, `<host>`, `<email>`, `<REDACTED>`, `<KEY>`, `<BLOB>`, `<JWT>`, `<CRED>` are placeholders from the redaction, not values in the log. Never say an address is missing or wrong because of a placeholder.
- Log times are UTC. Do not convert or compute ages yourself: copy the `NOW` and `CONTAINER STARTED` lines, which already give UTC, VN time and "ago".
- Many apps (Traefik, Argo CD) log only at start-up and on errors; Traefik access logs are off in this lab. Few or no lines is normal, not a fault.
- The cluster is powered off every evening; the first minutes after a morning cold start often show connection refused or timeouts that stop on their own.
- `LOGS: kubectl logs failed ... previous terminated container not found`: the container has not restarted; run again without `--previous`.

## Verification
- Every claim is backed by a quoted line of the script output.
- No other kubectl command was run.

## Security
- Output goes to a cloud LLM; the script redacts before printing and the filter runs on redacted text. Do not try to recover a hidden value (no `--grep` on parts of an address, no `kubectl logs` yourself).
- Read-only: `kubectl get pods` and `kubectl logs` with the `hermes-readonly` kubeconfig.
