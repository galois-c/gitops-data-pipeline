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

echo ">> Done. ArgoCD is up. Next, from the Mac run scripts/tunnel.sh."
