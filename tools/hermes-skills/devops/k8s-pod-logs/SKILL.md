---
name: k8s-pod-logs
description: Read the recent logs of one pod in the talos-kvm cluster with every IP address, host, e-mail and secret-like value redacted, repeated lines folded. Use when the user asks to see or search a pod's logs (errors in the last hour, lines about a word, the log before a restart). The kubernetes MCP tools have no log tool on purpose; use this skill instead.
version: 1.0.0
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
1. You need a namespace and a pod name or prefix. If missing, ask once with the clarify tool as free text ("namespace and pod, e.g. `keycloak keycloak-0`"); do not run `kubectl get pods -A` to search.
2. Run the script right away with the terminal tool, do not read the script file first:
   `bash scripts/pod-logs.sh <namespace> <pod-or-prefix> [-c container] [--since 30m|2h] [--grep word|other] [--previous]`
   - Default window is the last 1h. Use `--previous` for the log before the last restart.
   - `--grep` takes plain words joined by `|`, matched case-insensitive on the redacted text.
3. Summarise in at most 8 lines: what the log shows, quoting the lines that matter (with their time). Repeated lines are shown once as `first..last Nx`.
4. If the lines do not explain the problem, say so and suggest a wider `--since` or `--previous`, not a guess.

## Pitfalls
- `<ip>`, `<ip6>`, `<host>`, `<email>`, `<REDACTED>`, `<KEY>`, `<BLOB>`, `<JWT>`, `<CRED>` are placeholders from the redaction, not values in the log. Never say an address is missing or wrong because of a placeholder.
- Times are UTC; Vietnam time is UTC+7. Say which one you use.
- The cluster is powered off every evening; the first minutes after a morning cold start often show connection refused or timeouts that stop on their own.
- `LOGS: kubectl logs failed ... previous terminated container not found`: the container has not restarted; run again without `--previous`.

## Verification
- Every claim is backed by a quoted line of the script output.
- No other kubectl command was run.

## Security
- Output goes to a cloud LLM; the script redacts before printing and the filter runs on redacted text. Do not try to recover a hidden value (no `--grep` on parts of an address, no `kubectl logs` yourself).
- Read-only: `kubectl get pods` and `kubectl logs` with the `hermes-readonly` kubeconfig.
