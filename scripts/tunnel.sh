#!/usr/bin/env bash
# Run this ON THE MAC. Opens an SSH tunnel to the VM's minikube apiserver and
# writes a local kubeconfig so kubectl/argocd on the Mac drive the VM cluster.
# Leave it running; open a second terminal for kubectl. Ctrl-C closes the tunnel.
set -euo pipefail
: "${VM:?set VM to your VM's ssh target first, e.g. export VM=user@your-vm-host}"
PROFILE="${PROFILE:-gitops}"
LOCAL_PORT="${LOCAL_PORT:-8443}"
CERT_DIR="$HOME/.minikube-gitops"
KCFG="$HOME/.kube/gitops.config"

echo ">> Discovering apiserver port published on the VM..."
REMOTE_PORT="$(ssh "$VM" "docker port $PROFILE 8443/tcp" | head -1 | sed 's/.*://')"
[ -n "$REMOTE_PORT" ] || { echo "!! No apiserver port found — is 'minikube -p $PROFILE' running on the VM?"; exit 1; }
echo "   VM apiserver -> 127.0.0.1:$REMOTE_PORT"

echo ">> Fetching client certs from the VM..."
mkdir -p "$CERT_DIR" "$(dirname "$KCFG")"
scp -q "$VM:.minikube/profiles/$PROFILE/client.crt" "$CERT_DIR/client.crt"
scp -q "$VM:.minikube/profiles/$PROFILE/client.key" "$CERT_DIR/client.key"

echo ">> Writing $KCFG (context: $PROFILE)..."
cat > "$KCFG" <<EOF
apiVersion: v1
kind: Config
clusters:
- name: $PROFILE
  cluster:
    server: https://127.0.0.1:$LOCAL_PORT
    insecure-skip-tls-verify: true   # tunnel endpoint isn't in the cert SANs; fine for local learning
users:
- name: $PROFILE
  user:
    client-certificate: $CERT_DIR/client.crt
    client-key: $CERT_DIR/client.key
contexts:
- name: $PROFILE
  context: { cluster: $PROFILE, user: $PROFILE }
current-context: $PROFILE
EOF

echo ">> Tunnel open: localhost:$LOCAL_PORT -> VM 127.0.0.1:$REMOTE_PORT"
echo "   In another terminal:  export KUBECONFIG=$KCFG && kubectl get nodes"
echo "   For the ArgoCD UI:     kubectl -n argocd port-forward svc/argocd-server 8080:443"
echo "   (Ctrl-C here to close the tunnel.)"
exec ssh -N -L "$LOCAL_PORT:127.0.0.1:$REMOTE_PORT" "$VM"
