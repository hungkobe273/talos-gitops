#!/usr/bin/env python3
"""talos-prepull.py - keo san len w1, w2 cac image ma pod trong cum dang dung nhung node do chua co.

  talos-prepull.py                 # chi xem: node nao thieu image nao, khong doi gi
  talos-prepull.py --yes           # keo that, tung image mot, cho dia ranh giua cac lan
  talos-prepull.py --skip REGEX    # bo qua them image khop REGEX

Vi sao: 28/12 va 29/12 API nghen luc bat lanh vi worker keo image moi tren HDD chung.
Chay lai sau moi lan nang image, luc cum da yen (khong phai luc bat lanh hay image-scan 09:45).

- Danh sach image cua node lay tu `talosctl image list` (.status.images cua node chi giu 50 image).
- Bo qua: static pod, DaemonSet, pod da xong, pod khong the chay tren node do (nodeSelector, required
  nodeAffinity, PV gan node; vi du mssql va Prometheus ghim w3).
- talosctl keo khong dung imagePullSecret: image private se bao loi, script keo tiep image khac va thoat 1.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time

EP = "10.10.10.11"
WORKERS = {"w1": "10.10.10.21", "w2": "10.10.10.22"}
PSI_MAX = 15.0      # io some avg10 (%), cao hon thi cho
PSI_WAIT = 600      # giay cho toi da truoc moi image
PULL_TIMEOUT = 900
ENV = dict(os.environ)
ENV.setdefault("TALOSCONFIG", os.path.expanduser("~/talos-kvm/talosconfig"))
ENV.setdefault("KUBECONFIG", os.path.expanduser("~/talos-kvm/kubeconfig"))


def say(msg):
    print(time.strftime("%T"), msg, flush=True)


def out(*cmd, timeout=60):
    return subprocess.run(cmd, env=ENV, check=True, text=True, capture_output=True, timeout=timeout).stdout


def kube(*args):
    return json.loads(out("kubectl", "--request-timeout=30s", *args, "-o", "json"))["items"]


def psi():
    with open("/proc/pressure/io") as f:
        return float(re.search(r"some avg10=([\d.]+)", f.read()).group(1))


def norm(image):
    """Ten day du nhu containerd luu: docker.io/library/..., bo tag khi co digest."""
    name, _, digest = image.partition("@")
    first = name.split("/")[0]
    if "/" not in name:
        name = "docker.io/library/" + name
    elif first == "docker.io" and name.count("/") == 1:
        name = name.replace("docker.io/", "docker.io/library/", 1)
    elif "." not in first and ":" not in first and first != "localhost":
        name = "docker.io/" + name
    tagged = ":" in name.rsplit("/", 1)[-1]
    if digest:
        return (name.rsplit(":", 1)[0] if tagged else name) + "@" + digest
    return name if tagged else name + ":latest"


def images_on(ip):
    lines = out("talosctl", "-e", EP, "-n", ip, "image", "list").splitlines()
    have = {f[1]: " ".join(f[3:5]) for f in (l.split() for l in lines[1:]) if len(f) > 4}
    if not have:
        sys.exit(f"khong doc duoc danh sach image cua {ip}")
    return have


def term_ok(term, node):
    labels = node["metadata"]["labels"]
    if term.get("matchFields"):
        if any(node["metadata"]["name"] not in e.get("values", []) for e in term["matchFields"]):
            return False
    for e in term.get("matchExpressions", []):
        val, op, values = labels.get(e["key"]), e["operator"], e.get("values", [])
        ok = {"In": val in values, "NotIn": val not in values,
              "Exists": val is not None, "DoesNotExist": val is None}.get(op, True)
        if not ok:
            return False
    return True


def can_run(pod, node, pv_of):
    spec, labels = pod["spec"], node["metadata"]["labels"]
    if any(labels.get(k) != v for k, v in (spec.get("nodeSelector") or {}).items()):
        return False
    required = [((spec.get("affinity") or {}).get("nodeAffinity") or {})
                .get("requiredDuringSchedulingIgnoredDuringExecution")]
    for vol in spec.get("volumes", []):
        claim = (vol.get("persistentVolumeClaim") or {}).get("claimName")
        pv = pv_of.get((pod["metadata"]["namespace"], claim))
        if pv:
            required.append((pv["spec"].get("nodeAffinity") or {}).get("required"))
    return all(any(term_ok(t, node) for t in r["nodeSelectorTerms"]) for r in required if r)


def missing(skip):
    nodes = {a["address"]: n for n in kube("get", "nodes")
             for a in n["status"]["addresses"] if a["type"] == "InternalIP"}
    pv_of = {(p["spec"]["claimRef"]["namespace"], p["spec"]["claimRef"]["name"]): p
             for p in kube("get", "pv") if p["status"]["phase"] == "Bound"}
    pods = []
    for p in kube("get", "pods", "-A"):
        owner = (p["metadata"].get("ownerReferences") or [{}])[0].get("kind")
        if owner in ("Node", "DaemonSet") or (p["status"].get("phase") in ("Succeeded", "Failed") and owner != "Job"):
            continue
        pods.append(p)
    have = {w: images_on(ip) for w, ip in WORKERS.items()}
    sizes = {i: s for h in have.values() for i, s in h.items()}
    todo = []
    for w, ip in WORKERS.items():
        if ip not in nodes:
            sys.exit(f"khong thay node {w} ({ip})")
        need = {}
        for p in pods:
            if not can_run(p, nodes[ip], pv_of):
                continue
            for c in p["spec"].get("initContainers", []) + p["spec"]["containers"]:
                img = norm(c["image"])
                if img not in have[w] and not (skip and re.search(skip, img)):
                    need.setdefault(img, f'{p["metadata"]["namespace"]}/{p["metadata"]["name"]}')
        todo += [(w, ip, img, sizes.get(img, "chua ro"), who) for img, who in sorted(need.items())]
    return todo


def wait_quiet():
    end = time.time() + PSI_WAIT
    while (p := psi()) > PSI_MAX:
        if time.time() > end:
            return False
        say(f"PSI io {p} > {PSI_MAX}, cho 20 giay")
        time.sleep(20)
    return True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--yes", action="store_true", help="keo that")
    ap.add_argument("--skip", help="regex image bo qua")
    args = ap.parse_args()

    todo = missing(args.skip)
    say(f"PSI io some avg10 = {psi()}")
    for w, _, img, size, who in todo:
        say(f"{w} thieu {img} ({size}), vi du pod {who}")
    if not todo:
        say("w1, w2 du image")
        return 0
    if not args.yes:
        say(f"{len(todo)} image. Chi xem, chua keo gi. Keo that: them --yes")
        return 0

    failed = 0
    for w, ip, img, size, _ in todo:
        if not wait_quiet():
            say(f"DUNG: PSI io van cao sau {PSI_WAIT} giay. Chay lai sau, image da keo khong mat")
            return 1
        start = time.time()
        try:
            r = subprocess.run(["talosctl", "-e", EP, "-n", ip, "--namespace", "cri", "image", "pull", img],
                               env=ENV, text=True, capture_output=True, timeout=PULL_TIMEOUT)
            err = "" if r.returncode == 0 else ((r.stderr or r.stdout).strip().splitlines() or ["?"])[-1]
        except subprocess.TimeoutExpired:
            err = f"qua {PULL_TIMEOUT} giay"
        failed += bool(err)
        say(f"{w} {'LOI ' + err if err else 'xong'}: {img} ({size}), {time.time() - start:.0f} giay, PSI io {psi()}")

    left = missing(args.skip)
    say(f"con thieu {len(left)} image" + "".join(f"\n         {w} {img}" for w, _, img, _, _ in left))
    return 1 if failed or left else 0


if __name__ == "__main__":
    sys.exit(main())
