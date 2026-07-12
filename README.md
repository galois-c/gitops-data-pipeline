# GitOps Data Pipeline — a hands-on GitOps learning project

A deliberately small project to learn **GitOps**: Git is the single source of
truth, and a controller (**ArgoCD**) continuously reconciles a Kubernetes
cluster to match what's in Git. You never `kubectl apply` the app by hand —
you `git push`, and the cluster changes itself.

The demo workload is a tiny **data-processing pipeline** (ingest → process →
serve) that is **orchestrated, automated, and hardened** entirely through
declarative YAML.

```
  Mac (control plane)                         VM  (remote workload host)
  ┌───────────────────────┐   git push   ┌──────────────────────────────────┐
  │ git + gh              │ ───────────▶ GitHub ◀── ArgoCD polls repo        │
  │ kubectl / argocd CLI  │                 │   minikube profile "gitops"     │
  │  via SSH tunnel ──────┼──ssh -L 8443───▶│   ├─ argocd  ns (ArgoCD)        │
  └───────────────────────┘                 │   └─ datapipe ns (the pipeline) │
                                            └──────────────────────────────────┘
```

## What's in here

| Path | What it is |
|------|-----------|
| `k8s/base/` | The pipeline as Kubernetes manifests (Kustomize base) |
| `k8s/base/cronworkflow.yaml` | The Argo Workflows DAG (ingest→process, ordered) |
| `k8s/base/workflow-rbac.yaml` | ServiceAccount + RBAC the workflow runs under |
| `k8s/overlays/dev/` | Per-environment customization (the "dev" env) |
| `argocd/application.yaml` | The ArgoCD `Application` — points ArgoCD at this repo |
| `scripts/vm-bootstrap.sh` | (on VM) start minikube + install ArgoCD |
| `scripts/tunnel.sh` | (on Mac) SSH tunnel + local kubeconfig |
| `scripts/get-argocd-password.sh` | (on Mac) fetch the ArgoCD admin password |

### The pipeline (all declarative — the "code" is a ConfigMap)
- **`datapipe-pipeline` CronWorkflow** (Argo Workflows, every 5 min) — runs a
  **DAG** that executes `ingest` then `process` **strictly in order**: process
  starts only if ingest succeeds. This is the orchestration layer.
  - `ingest` — writes a batch of synthetic sensor readings to `raw/`.
  - `process` — aggregates `raw/` into `processed/latest.json` (count, min/max/avg).
- **`viewer` Deployment + Service** — serves `processed/latest.json` over HTTP.

No image is built and no registry is used: a stock, digest-pinned
`python:3.12-slim` runs scripts mounted from `k8s/base/configmap-scripts.yaml`.

### Two tools, two jobs
| Tool | Role |
|------|------|
| **ArgoCD** | *Continuous delivery* — keeps the cluster matching Git (this repo). |
| **Argo Workflows** | *Orchestration* — runs the pipeline steps as an ordered DAG with dependencies, retries, and per-step pods. |

The Argo Workflows controller is bootstrap infra (installed once, like ArgoCD).
The **pipeline itself** (`cronworkflow.yaml` + `workflow-rbac.yaml`) lives in Git
and is deployed by ArgoCD — so the orchestration is GitOps-managed too.

> **Hardening note:** Argo injects `init`/`wait` sidecars into every workflow
> pod. Because the `datapipe` namespace enforces the `restricted` Pod Security
> Standard, those injected containers must also be non-root / no-caps — done via
> the controller's `executor.securityContext` (see `scripts/vm-bootstrap.sh`).

### Hardening (the "harden" in the pipeline)
Every pod runs: non-root (`runAsUser: 1000`), no privilege escalation, **all
Linux capabilities dropped**, **read-only root filesystem**, seccomp
`RuntimeDefault`, and explicit CPU/memory requests **and** limits. The
namespace adds a **ResourceQuota + LimitRange**, **default-deny NetworkPolicy**
(plus a scoped allow for the viewer), and the **`restricted` Pod Security
Standard** so any non-conforming pod is rejected at admission.

## Setup

### 0. One-time host prerequisite (on the VM, needs sudo)
The shared VM defaults to `fs.inotify.max_user_instances=128`, too low for a
host already running many containers — minikube's internal systemd would fail
with *"Too many open files"*. Raise the ceiling once (safe; only lifts a limit):
```bash
echo 'fs.inotify.max_user_instances=512' | sudo tee /etc/sysctl.d/99-inotify.conf
sudo sysctl -w fs.inotify.max_user_instances=512
```

### 1. Bootstrap the cluster (on the VM)
```bash
ssh "$VM"                     # your VM, e.g. export VM=user@your-vm-host
bash vm-bootstrap.sh          # start minikube profile 'gitops' + install ArgoCD
```

### 2. Wire up the Mac control plane (on the Mac)
```bash
export VM=user@your-vm-host   # the scripts read $VM; nothing host-specific is committed
./scripts/tunnel.sh           # opens the SSH tunnel; leave running
# in a second terminal:
export KUBECONFIG=$HOME/.kube/gitops.config
kubectl get nodes             # talks to the VM cluster through the tunnel
```

### 3. Log into ArgoCD (on the Mac, tunnel open)
```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443 &
./scripts/get-argocd-password.sh                 # prints the admin password
argocd login localhost:8080 --username admin --insecure
# UI: https://localhost:8080
```

### 4. Deploy via GitOps — the last manual step
```bash
kubectl apply -f argocd/application.yaml
```
ArgoCD now pulls this repo and deploys `k8s/overlays/dev`. From here on, **Git
is in charge.**

## Prove the GitOps loop works

**It's running:**
```bash
argocd app get datapipe                          # Synced / Healthy
kubectl -n datapipe get cronjobs,pods,pvc
# after ~5 min there's processed output:
kubectl -n datapipe port-forward svc/viewer 9000:80 &
curl -s localhost:9000/latest.json
```

**Auto-sync on push (the core "aha"):** change something in Git and watch it
land with no `kubectl apply` — e.g. edit `schedule:` in
`k8s/base/cronjob-ingest.yaml`, then:
```bash
git commit -am "ingest every 2 minutes" && git push
argocd app get datapipe          # OutOfSync -> Syncing -> Synced
```

**Self-heal on drift:** manually change the cluster and watch ArgoCD revert it:
```bash
kubectl -n datapipe scale deploy/viewer --replicas=3
# ArgoCD detects drift and scales it back to the Git-declared 1
argocd app get datapipe
```

**Hardening holds:**
```bash
kubectl -n datapipe get deploy viewer \
  -o jsonpath='{.spec.template.spec.containers[0].securityContext}'; echo
kubectl -n datapipe describe resourcequota
```

## Teardown (leave the shared VM clean)
```bash
# on the VM — removes ONLY this cluster, not the pre-existing 'minikube' profile
minikube -p gitops delete
# on the Mac — Ctrl-C the tunnel; optionally: rm ~/.kube/gitops.config
```

## Key ideas to take away
- **Declarative + versioned:** the cluster's desired state is a Git commit. Roll
  back = `git revert`.
- **Pull, not push:** ArgoCD pulls from Git into the cluster; CI never needs
  cluster credentials.
- **Continuous reconciliation:** drift is detected and corrected automatically —
  the cluster converges to Git, always.
- **Hardening as code:** security posture (non-root, read-only, quotas, network
  policy) lives in the same reviewed, versioned manifests as the app.
