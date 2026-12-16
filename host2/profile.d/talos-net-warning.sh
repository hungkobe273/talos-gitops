# /etc/profile.d/talos-net-warning.sh (16/12): bao khi ssh vao host2 neu talos-net-precheck thay chua co Internet.
if [ -r /run/talos-net/state ]; then
  case "$(cut -d' ' -f1 /run/talos-net/state)" in
    PORTAL) echo ">>> CANH BAO: host2 bi captive portal chan. Dang nhap portal truoc, roi kiem: kubectl get node w3" ;;
    NONE)   echo ">>> CANH BAO: host2 chua co Internet. Kiem mang; w3, Vault, Keycloak, Argo CD se loi" ;;
  esac
fi
