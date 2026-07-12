#!/usr/bin/env bash
# Prints the ArgoCD initial admin password. Run on the Mac with the tunnel open.
set -euo pipefail
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/gitops.config}"
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d
echo
