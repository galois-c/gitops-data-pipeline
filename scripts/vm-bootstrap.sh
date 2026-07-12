#!/usr/bin/env bash
# Run this ON the VM (ssh into it first), then:  bash vm-bootstrap.sh
# Creates an isolated minikube cluster and installs ArgoCD. No sudo needed for
# these steps — BUT see the one-time PREREQUISITE below.
set -euo pipefail
PROFILE=gitops

# --- PREREQUISITE (one-time, needs sudo) -------------------------------------
# This shared host defaults to fs.inotify.max_user_instances=128, too low for a
# box already running many containers, so minikube's internal systemd fails with
# "Failed to create control group inotify object: Too many open files".
# Raise the ceiling once (safe; only lifts a limit, disrupts nothing):
#   echo 'fs.inotify.max_user_instances=512' | sudo tee /etc/sysctl.d/99-inotify.conf
#   sudo sysctl -w fs.inotify.max_user_instances=512
# -----------------------------------------------------------------------------

echo ">> Starting minikube profile '$PROFILE' (docker driver, isolated from the existing profile & host ports)..."
minikube start -p "$PROFILE" --driver=docker --cpus=4 --memory=8g

echo ">> Installing ArgoCD..."
kubectl --context "$PROFILE" create namespace argocd --dry-run=client -o yaml \
  | kubectl --context "$PROFILE" apply -f -
kubectl --context "$PROFILE" -n argocd apply \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

echo ">> Waiting for ArgoCD to become ready (a few minutes on first pull)..."
kubectl --context "$PROFILE" -n argocd rollout status deploy/argocd-server --timeout=300s
kubectl --context "$PROFILE" -n argocd rollout status deploy/argocd-repo-server --timeout=300s

# --- Argo Workflows (orchestration engine) -----------------------------------
# Cluster-scoped so it can run workflows in the datapipe namespace. Pinned to a
# k8s 1.28-compatible release.
AWF_VERSION=v3.7.16
echo ">> Installing Argo Workflows $AWF_VERSION..."
kubectl --context "$PROFILE" create namespace argo --dry-run=client -o yaml \
  | kubectl --context "$PROFILE" apply -f -
kubectl --context "$PROFILE" -n argo apply --server-side --force-conflicts \
  -f "https://github.com/argoproj/argo-workflows/releases/download/$AWF_VERSION/install.yaml"

echo ">> Hardening the Argo executor so workflow pods pass the datapipe 'restricted' PSS..."
kubectl --context "$PROFILE" -n argo patch configmap workflow-controller-configmap --type merge -p '{
  "data": {"executor": "resources:\n  requests:\n    cpu: 10m\n    memory: 32Mi\n  limits:\n    cpu: 100m\n    memory: 64Mi\nsecurityContext:\n  runAsNonRoot: true\n  runAsUser: 1000\n  allowPrivilegeEscalation: false\n  readOnlyRootFilesystem: true\n  capabilities:\n    drop: [ALL]\n  seccompProfile:\n    type: RuntimeDefault\n"}
}'
kubectl --context "$PROFILE" -n argo rollout restart deploy/workflow-controller
kubectl --context "$PROFILE" -n argo rollout status deploy/workflow-controller --timeout=180s

echo ">> Done. ArgoCD + Argo Workflows are up. Next, from the Mac run scripts/tunnel.sh."
