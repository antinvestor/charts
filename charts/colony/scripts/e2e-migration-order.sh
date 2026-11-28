#!/usr/bin/env bash
# End-to-end check, against a real cluster (CI: kind), that the migration Job completes before the Deployment is
# created (first install) or rolled (upgrade), that a failed migration leaves the running Deployment untouched, and
# that a release installed by the previous chart version upgrades cleanly.
#
# Usage: e2e-migration-order.sh [previous-chart-dir]
#   HELM=<helm binary> (default helm); the current kube context must point at a disposable cluster.
#
# The workload is busybox: the Deployment's pods need not become ready (no --wait), only the ordering of the
# Job's completion and the Deployment/ReplicaSet creation is asserted.

set -euo pipefail

chart_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
previous_chart=${1:-}
helm=${HELM:-helm}
ns=colony-e2e-$RANDOM
rel=hooksvc

fail() { echo "FAIL: $*" >&2; kubectl -n "$ns" get all,sa -o wide >&2 || true; exit 1; }
ts() { date -d "$1" +%s; }

kubectl create namespace "$ns" >/dev/null
trap 'kubectl delete namespace "$ns" --wait=false >/dev/null 2>&1 || true' EXIT

common=(
  --namespace "$ns"
  --set image.repository=busybox
  --set image.pullPolicy=IfNotPresent
  --set replicaCount=1
  --set livenessProbe=null --set readinessProbe=null --set startupProbe=null
  --set migration.enabled=true
  --set migration.backoffLimit=0
  --set migration.ttlSecondsAfterFinished=null
  --set authorization.mode=enforced
  --set fluxcd.enabled=false --set gateway.enabled=false --set externalDNS.enabled=false
  --set autoscaling.enabled=false --set podDisruptionBudget.enabled=false --set networkPolicy.enabled=false
  --set migration.activeDeadlineSeconds=240
  --timeout 5m
)

migrate_ok=(--set-json 'migration.args=["sh","-c","sleep 8; echo migrated"]')
migrate_fail=(--set-json 'migration.args=["sh","-c","echo boom; exit 1"]')

job_completed_at() { kubectl -n "$ns" get job "$rel-migration" -o jsonpath='{.status.completionTime}'; }
deploy_image() { kubectl -n "$ns" get deploy "$rel" -o jsonpath='{.spec.template.spec.containers[0].image}'; }
newest_rs_created_at() {
  kubectl -n "$ns" get rs -l "app.kubernetes.io/instance=$rel" \
    --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.creationTimestamp}'
}

assert_migrated_before() { # <what> <resource creation timestamp>
  local done_at
  done_at=$(job_completed_at)
  [ -n "$done_at" ] || fail "$1: migration Job has no completionTime"
  [ "$(ts "$2")" -ge "$(ts "$done_at")" ] || fail "$1 created at $2, before the migration completed at $done_at"
  echo "ok: $1 created at $2, migration completed at $done_at"
}

if [ -n "$previous_chart" ]; then
  echo "== install with previous chart ($previous_chart)"
  $helm install "$rel" "$previous_chart" "${common[@]}" --set image.tag=1.36.1 "${migrate_ok[@]}"
  echo "== upgrade previous -> current"
  $helm upgrade "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.37.0 "${migrate_ok[@]}"
  assert_migrated_before "ReplicaSet after upgrade from previous chart" "$(newest_rs_created_at)"
  [ "$(kubectl -n "$ns" get sa "$rel" -o jsonpath='{.metadata.annotations.meta\.helm\.sh/release-name}')" = "$rel" ] \
    || fail "ServiceAccount lost its release ownership"
  $helm uninstall "$rel" --namespace "$ns" --wait
  kubectl -n "$ns" delete job,sa --all --wait >/dev/null
fi

echo "== first install refuses a pre-existing ServiceAccount the release does not own"
kubectl -n "$ns" create serviceaccount "$rel" >/dev/null
foreign_uid=$(kubectl -n "$ns" get sa "$rel" -o jsonpath='{.metadata.uid}')
if out=$($helm install "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.36.1 "${migrate_ok[@]}" 2>&1); then
  fail "install succeeded over a foreign ServiceAccount"
fi
grep -q "not owned by release" <<<"$out" || fail "unexpected install error: $out"
[ "$(kubectl -n "$ns" get sa "$rel" -o jsonpath='{.metadata.uid}')" = "$foreign_uid" ] \
  || fail "foreign ServiceAccount was deleted/recreated"
echo "ok: foreign ServiceAccount left untouched, install refused"
$helm uninstall "$rel" --namespace "$ns" >/dev/null 2>&1 || true
kubectl -n "$ns" delete sa "$rel" --wait >/dev/null

echo "== first install"
$helm install "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.36.1 "${migrate_ok[@]}"
assert_migrated_before "Deployment on first install" \
  "$(kubectl -n "$ns" get deploy "$rel" -o jsonpath='{.metadata.creationTimestamp}')"
[ "$(kubectl -n "$ns" get job "$rel-migration" -o jsonpath='{.spec.template.spec.serviceAccountName}')" = "$rel" ] \
  || fail "migration Job does not run as the release ServiceAccount"

echo "== upgrade (adopts the install-hook ServiceAccount, migration before rollout)"
$helm upgrade "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.37.0 "${migrate_ok[@]}"
assert_migrated_before "ReplicaSet on upgrade" "$(newest_rs_created_at)"
$helm get manifest "$rel" --namespace "$ns" | grep -q '^kind: ServiceAccount' \
  || fail "ServiceAccount was not adopted into the release on the first upgrade"

echo "== upgrade with a failing migration leaves the Deployment untouched"
if $helm upgrade "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.36.1 "${migrate_fail[@]}"; then
  fail "upgrade succeeded although the migration failed"
fi
[ "$(deploy_image)" = "busybox:1.37.0" ] || fail "Deployment rolled to $(deploy_image) despite the failed migration"
[ "$(kubectl -n "$ns" get job "$rel-migration" -o jsonpath='{.status.failed}')" -ge 1 ] \
  || fail "failed migration Job was not kept for inspection"
echo "ok: Deployment still on $(deploy_image), failed Job kept"

echo "== retry after the failure (before-hook-creation replaces the failed Job)"
$helm upgrade "$rel" "$chart_dir" "${common[@]}" --set image.tag=1.35.0 "${migrate_ok[@]}"
assert_migrated_before "ReplicaSet after retry" "$(newest_rs_created_at)"
[ "$(deploy_image)" = "busybox:1.35.0" ] || fail "Deployment not rolled after a successful migration"

$helm uninstall "$rel" --namespace "$ns" --wait
kubectl -n "$ns" get sa "$rel" >/dev/null 2>&1 && fail "adopted ServiceAccount survived uninstall"

echo "colony migration ordering e2e passed ($($helm version --short))"
