---
name: k8s-action
description: Ask a human to approve one write action on the talos-kvm cluster (restart a Deployment or Argo Rollout, delete one failed pod, run a CronJob now). The request is posted to the Telegram group with Approve / Deny buttons and runs only after an approver presses Approve. Use when the user asks you to restart, delete a broken pod or re-run a job, or when a fix you found needs one of these actions.
version: 1.1.1
platforms: [linux]
metadata:
  hermes:
    tags: [kubernetes, action, approval]
    category: devops
---
# Kubernetes action with human approval

## When to Use
- The user asks to restart an app, delete a crashed or finished pod, or run a CronJob now.
- You diagnosed a problem (for example with k8s-pod-triage) and one of these actions would fix it: propose it, and request it only when the user agrees.

## Procedure
1. Allowed actions, nothing else:
   - `restart <namespace> <deployment, rollout or statefulset>`
   - `delete-pod <namespace> <pod>` (only Failed, Succeeded or CrashLoopBackOff pods; the approver refuses others)
   - `run-cronjob <namespace> <cronjob>`
   Allowed namespaces: `demo` (all three actions), `traefik` and `keycloak` (restart, delete-pod; no run-cronjob). Restarting keycloak (1 replica) stops SSO for 1-2 minutes: say so in the reason. Anything else: say it is not allowed yet and give the command for a human.
2. Run once with the terminal tool: `bash scripts/k8s-action.sh request <action> <namespace> <name> <reason>`. The reason is one short sentence in the user's language saying why (what you saw).
3. Read the last line:
   - `STATUS pending`: reply one short line only, e.g. "Đã gửi yêu cầu <id>, duyệt trên tin của Talos Action." Your reply often arrives after the approver's message and even after someone approved, so do not describe what will happen next and do not repeat the command. Stop; do not poll.
   - `STATUS rejected`: quote the reason after `|` (for example the pod is Running, or the namespace is not allowed).
   - `STATUS unknown`: the approver service did not answer; say so.
4. If the user later asks whether it ran: `bash scripts/k8s-action.sh status <id>` once, and report `done`, `failed`, `denied` or `expired` with the detail.

## Pitfalls
- Never run `kubectl delete/patch/rollout/create/scale` yourself: you have no write rights and a policy hook blocks them. This script is the only way.
- One request per action. Do not send the same request again while one is pending.
- demo-app is an Argo Rollout, not a Deployment: `restart demo demo-app` is correct; the approver picks the kind.
- Scaling, editing limits or images is not offered: Argo CD restores Git within minutes. Say the change has to go through Git.
- The approver posts the exact kubectl command; do not repeat it in your reply.

## Verification
- `REQUEST <id> ...` followed by `STATUS pending` means the buttons are in the group.
