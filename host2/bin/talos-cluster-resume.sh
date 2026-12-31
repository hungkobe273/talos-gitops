#!/usr/bin/env bash
# talos-cluster-resume.sh - tra lai cac app ma talos-cluster-stop.sh da tam dung (10/11).
# Chay boi talos-cluster-resume.service luc host2 boot; chay tay duoc khi bat VM bang tay (runbook 2.3):
#   sudo systemctl start talos-cluster-resume.service   (hoac chay thang script nay)
# Cho API song va instance-manager Longhorn tren w1, w2 Ready SAU lan bat VM gan nhat (trang thai cu trong API
# khong tinh), roi tra replicas cho workload co annotation talos-stop-replicas (scale thang) va go skip-reconcile
# tren app co dau talos-stop; pod gan volume Longhorn sach (khong faulted, khong rebuild). Khong co app nao bi tam
# dung thi thoat ngay.
# Cold start 10/11 11:06 ban dau chi go skip-reconcile de Argo CD tra replicas: app monitoring (kube-prometheus-stack)
# sync mat 7 phut, toi luot Grafana da 4 phut sau -> Grafana Ready +11:31. Nen scale thang truoc.
# 31/12: app monitoring (Grafana) tra sau cung, sau khi argocd-application-controller da o w3. 30/12 Grafana khoi dong
# tren w2 trong khi controller con o do -> w2 thieu RAM, HDD nghen, API chap chon; 31/12 doi controller truoc thi khong.
# Cho toi da CONTROLLER_WAIT giay (0 = bo qua buoc nay); het gio thi van tra Grafana.
set -uo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/talos-kvm/kubeconfig}"
K="kubectl --request-timeout=10s"
TIMEOUT="${RESUME_TIMEOUT:-3600}"
CONTROLLER_WAIT="${CONTROLLER_WAIT:-420}"   # du ngan de xong truoc khi watchdog bao "app van tam dung"
CTL=argocd-application-controller
WORKERS="w1=talos-hdl-7jo w2=talos-iv6-z5m"
end=$(( $(date +%s) + TIMEOUT ))
say() { echo "$(date +%T) $*"; }
# 24/12: dang bat lai cum -> bo dau tat co ke hoach, watchdog kiem va bao binh thuong
rm -f "${PLANNED_STOP_FILE:-/var/lib/talos-watchdog/planned-stop}"

vm_start() {  # epoch luc tien trinh qemu cua VM bat dau (0 neu VM khong chay)
  local pid; pid=$(pgrep -f "guest=$1," | head -1)
  [[ -n $pid ]] && date -d "$(ps -o lstart= -p "$pid")" +%s || echo 0
}

paused=""
until paused=$($K -n argocd get application -o jsonpath='{range .items[*]}{.metadata.name}={.metadata.annotations.talos-stop}{" "}{end}' 2>/dev/null); do
  (( $(date +%s) >= end )) && { say "het ${TIMEOUT}s ma API chua song"; exit 1; }
  sleep 5
done
paused=$(tr ' ' '\n' <<<"$paused" | grep -v '=$' | grep -v '^$' | cut -d= -f1 | tr '\n' ' ')
# 13/11: stop script tat ca w3; bat cum lai trong ngay thi w3 chi len lai luc 08:15 hom sau.
w3_ready=$($K get node w3 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
[[ $w3_ready == True ]] || say "LUU Y: w3 (GCP) chua Ready. Neu ngoai 08:15-17:15 hoac vua tat cum giua gio: tu laptop gcloud compute instances start w3 --zone asia-southeast1-b"
[[ -z $paused ]] && { say "khong co app nao bi tam dung, thoat"; exit 0; }
say "app dang tam dung: $paused"

for pair in $WORKERS; do
  vm=${pair%%=*}; node=${pair#*=}
  while :; do
    since=$(vm_start "$vm")
    ready=$($K -n longhorn-system get pod -l longhorn.io/component=instance-manager --field-selector spec.nodeName="$node" \
      -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}={.status.conditions[?(@.type=="Ready")].lastTransitionTime}{" "}{end}' 2>/dev/null)
    ok=0
    for r in $ready; do
      [[ ${r%%=*} == True ]] || continue
      t=$(date -d "${r#*=}" +%s 2>/dev/null || echo 0)
      (( since > 0 && t >= since )) && ok=1
    done
    (( ok )) && { say "instance-manager Longhorn tren $vm ($node) Ready"; break; }
    (( $(date +%s) >= end )) && { say "het ${TIMEOUT}s ma Longhorn tren $vm chua Ready, van tra lai app"; break; }
    sleep 5
  done
done

# Tra replicas truoc (pod tao ngay) roi go annotation tren workload; Git cung so replicas nen Argo CD van Synced
restore_workloads() {  # $1: "only" hoac "except" namespace monitoring
  local r kind ns name rep
  for r in $($K get deploy,sts -A -o jsonpath='{range .items[*]}{.kind}|{.metadata.namespace}|{.metadata.name}|{.metadata.annotations.talos-stop-replicas}{" "}{end}' 2>/dev/null); do
    IFS='|' read -r kind ns name rep <<<"$r"
    [[ -n $rep ]] || continue
    if [[ $ns == monitoring ]]; then [[ $1 == only ]] || continue; else [[ $1 == except ]] || continue; fi
    $K -n "$ns" scale "${kind,,}/$name" --replicas="$rep" >/dev/null \
      && $K -n "$ns" annotate "${kind,,}/$name" talos-stop-replicas- >/dev/null 2>&1 \
      && say "da tra $ns/${kind,,}/$name ve $rep replicas" \
      || say "LOI khi tra replicas $ns/$name"
  done
}

release_app() {
  $K -n argocd annotate application "$1" argocd.argoproj.io/skip-reconcile- talos-stop- >/dev/null \
    && $K -n argocd annotate application "$1" argocd.argoproj.io/refresh=normal --overwrite >/dev/null \
    && say "da tra lai app $1 cho Argo CD" \
    || say "LOI khi go annotation app $1"
}

w3_usable() {  # Ready, khong cordon, khong taint nao ngoai cloud, va kubelet vua gia han lease (Ready cu khong tinh)
  local s renew
  s=$($K get node w3 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}|{.spec.unschedulable}|{.spec.taints[*].key}' 2>/dev/null) || return 1
  [[ $s == "True||cloud" || $s == "True||" ]] || return 1
  renew=$($K -n kube-node-lease get lease w3 -o jsonpath='{.spec.renewTime}' 2>/dev/null) || return 1
  renew=$(date -d "$renew" +%s 2>/dev/null) || return 1
  (( $(date +%s) - renew <= 60 ))
}

# Controller chi uu tien w3 (affinity mem) nen bat lanh xong hay nam lai w2. Xoa pod dung mot lan de xep lai.
controller_to_w3() {
  local stop s node uid ready old=""
  (( CONTROLLER_WAIT > 0 )) || return 0
  [[ $($K -n argocd get sts "$CTL" -o jsonpath='{.spec.replicas}' 2>/dev/null) == 0 ]] && { say "$CTL dang o 0 ban, bo qua"; return 0; }
  stop=$(( $(date +%s) + CONTROLLER_WAIT ))
  (( stop > end )) && stop=$end
  while :; do
    if w3_usable; then
      s=$($K -n argocd get pod "$CTL-0" -o jsonpath='{.spec.nodeName}|{.metadata.uid}|{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || s=""
      IFS='|' read -r node uid ready <<<"$s"
      if [[ $node == w3 && $ready == True ]]; then say "$CTL Ready tren w3"; return 0; fi
      if [[ -n $node && $node != w3 ]]; then
        if [[ -z $old ]]; then
          say "$CTL dang o $node, xoa pod de xep lai len w3"
          $K -n argocd delete pod "$CTL-0" --wait=false >/dev/null && old=$uid || say "LOI khi xoa pod $CTL-0, thu lai"
        elif [[ $uid != "$old" ]]; then
          say "LUU Y: $CTL xep lai van o $node, khong xoa nua"; return 1
        fi
      fi
    fi
    (( $(date +%s) >= stop )) && { say "LUU Y: het thoi gian cho (${CONTROLLER_WAIT}s) ma $CTL chua Ready tren w3, van tra Grafana"; return 1; }
    sleep 5
  done
}

restore_workloads except
for app in $paused; do [[ $app == monitoring ]] || release_app "$app"; done
if [[ " $paused " == *" monitoring "* ]]; then controller_to_w3; fi
restore_workloads only
for app in $paused; do [[ $app != monitoring ]] || release_app "$app"; done
