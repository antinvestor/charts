#!/usr/bin/env bash
# Contract test: the migration Job is a real Helm pre-install/pre-upgrade hook, so Helm (and Flux helm-controller,
# which runs the Helm SDK) waits for it to complete before it applies the Deployment. On a first install the
# release's ServiceAccount does not exist yet when pre-install hooks run, so the chart renders it as an earlier
# pre-install hook carrying Helm ownership metadata; on upgrades it is an ordinary release resource (adopted).

set -euo pipefail

command -v yq >/dev/null || { echo "yq (mikefarah v4) is required" >&2; exit 1; }

chart_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

fail() { echo "FAIL: $*" >&2; exit 1; }

render() { helm template hook-smoke "$chart_dir" --namespace core "$@"; }

# field <rendered> <kind> <yq path>
field() { yq -r "select(.kind == \"$2\") | $3" <<<"$1"; }

assert_eq() { [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"; }

install=$(render --set migration.enabled=true)
upgrade=$(render --is-upgrade --set migration.enabled=true)

for mode in install upgrade; do
  rendered=${!mode}
  assert_eq "$mode Job name (stable, so before-hook-creation replaces the previous run)" \
    "$(field "$rendered" Job '.metadata.name')" "hook-smoke-migration"
  assert_eq "$mode Job hook" "$(field "$rendered" Job '.metadata.annotations."helm.sh/hook"')" "pre-install,pre-upgrade"
  assert_eq "$mode Job hook weight" "$(field "$rendered" Job '.metadata.annotations."helm.sh/hook-weight"')" "0"
  assert_eq "$mode Job hook delete policy" \
    "$(field "$rendered" Job '.metadata.annotations."helm.sh/hook-delete-policy"')" "before-hook-creation"
  if grep -Fq 'helm.toolkit.fluxcd.io/hook' <<<"$rendered"; then
    fail "$mode: non-Helm hook annotation rendered (Helm ignores helm.toolkit.fluxcd.io/hook)"
  fi
  assert_eq "$mode Job runs as the release ServiceAccount" \
    "$(field "$rendered" Job '.spec.template.spec.serviceAccountName')" "hook-smoke"
  assert_eq "$mode Deployment is a release resource" \
    "$(field "$rendered" Deployment '.metadata.annotations."helm.sh/hook" // "none"')" "none"
done

# First install: ServiceAccount is a pre-install hook ordered before the Job, never deleted by Helm, and carries the
# ownership metadata that lets the first upgrade adopt it as a release resource.
assert_eq "install SA hook" "$(field "$install" ServiceAccount '.metadata.annotations."helm.sh/hook"')" "pre-install"
assert_eq "install SA hook weight" \
  "$(field "$install" ServiceAccount '.metadata.annotations."helm.sh/hook-weight"')" "-10"
assert_eq "install SA hook delete policy" \
  "$(field "$install" ServiceAccount '.metadata.annotations."helm.sh/hook-delete-policy"')" "before-hook-creation"
assert_eq "install SA release-name" \
  "$(field "$install" ServiceAccount '.metadata.annotations."meta.helm.sh/release-name"')" "hook-smoke"
assert_eq "install SA release-namespace" \
  "$(field "$install" ServiceAccount '.metadata.annotations."meta.helm.sh/release-namespace"')" "core"
assert_eq "install SA managed-by" \
  "$(field "$install" ServiceAccount '.metadata.labels."app.kubernetes.io/managed-by"')" "Helm"

# Upgrade: ServiceAccount is an ordinary release resource.
assert_eq "upgrade SA is not a hook" \
  "$(field "$upgrade" ServiceAccount '.metadata.annotations."helm.sh/hook" // "none"')" "none"

# Without a migration there is nothing to order, so the ServiceAccount stays an ordinary resource on install too.
no_migration=$(render)
assert_eq "no-migration SA is not a hook" \
  "$(field "$no_migration" ServiceAccount '.metadata.annotations."helm.sh/hook" // "none"')" "none"
[ -z "$(field "$no_migration" Job '.metadata.name')" ] || fail "migration Job rendered while disabled"

# User ServiceAccount annotations are kept alongside the hook metadata.
annotated=$(render --set migration.enabled=true --set-string 'serviceAccount.annotations.example\.com/role=r1')
assert_eq "install SA keeps user annotations" \
  "$(field "$annotated" ServiceAccount '.metadata.annotations."example.com/role"')" "r1"

# Externally managed ServiceAccount: nothing to create, the Job still uses it.
external=$(render --set migration.enabled=true --set serviceAccount.create=false --set-string serviceAccount.name=ext)
[ -z "$(field "$external" ServiceAccount '.metadata.name')" ] || fail "ServiceAccount rendered with create=false"
assert_eq "external SA used by Job" "$(field "$external" Job '.spec.template.spec.serviceAccountName')" "ext"

# Delete policy and weight are configurable.
custom=$(render --set migration.enabled=true \
  --set-string migration.hook.deletePolicy='before-hook-creation\,hook-succeeded' \
  --set-string migration.hook.weight=5)
assert_eq "custom delete policy" \
  "$(field "$custom" Job '.metadata.annotations."helm.sh/hook-delete-policy"')" "before-hook-creation,hook-succeeded"
assert_eq "custom weight" "$(field "$custom" Job '.metadata.annotations."helm.sh/hook-weight"')" "5"

if render --set migration.enabled=true --set-string migration.hook.weight=-10 >/dev/null 2>&1; then
  fail "migration hook weight at or below the ServiceAccount hook weight was accepted"
fi

# Setup selection: by default the Job runs only the migrate step (argv "setup migrate", no DO_SETUP), so a pre-install
# hook never depends on a running service (permission registration, signer, tenancy registering with itself).
assert_eq "default args (migrate step only)" "$(field "$install" Job '.spec.template.spec.containers[0].args | join(" ")')" "setup migrate"
assert_eq "DO_SETUP not injected by default" \
  "$(field "$install" Job '.spec.template.spec.containers[0].env | map(select(.name == "DO_SETUP")) | length')" "0"
do_setup=$(render --set migration.enabled=true --set migration.doSetup=true)
assert_eq "doSetup=true injects DO_SETUP" \
  "$(field "$do_setup" Job '.spec.template.spec.containers[0].env[] | select(.name == "DO_SETUP") | .value')" "true"

# The deadline must fit in the release timeout the hook runs under (Flux/Helm default 5m).
assert_eq "default deadline below default hook timeout" \
  "$(field "$install" Job '.spec.activeDeadlineSeconds < 300')" "true"
if render --set migration.enabled=true --set migration.activeDeadlineSeconds=900 >/dev/null 2>&1; then
  fail "activeDeadlineSeconds above the declared hook timeout was accepted"
fi
long=$(render --set migration.enabled=true --set migration.activeDeadlineSeconds=900 --set migration.hook.timeoutSeconds=1200)
assert_eq "deadline accepted below a declared longer timeout" "$(field "$long" Job '.spec.activeDeadlineSeconds')" "900"

# hook.enabled=false: the Job is an ordinary release resource as before (per-revision name), the SA is never a hook,
# and the deadline is not tied to the hook timeout.
plain=$(render --set migration.enabled=true --set migration.hook.enabled=false --set migration.activeDeadlineSeconds=900)
assert_eq "plain Job is not a hook" "$(field "$plain" Job '.metadata.annotations."helm.sh/hook" // "none"')" "none"
assert_eq "plain Job name per revision" "$(field "$plain" Job '.metadata.name')" "hook-smoke-migration-1"
assert_eq "plain install SA is not a hook" \
  "$(field "$plain" ServiceAccount '.metadata.annotations."helm.sh/hook" // "none"')" "none"
if grep -Fq 'helm.toolkit.fluxcd.io/hook' <<<"$plain"; then fail "plain Job carries Flux hook annotations"; fi

echo "colony migration hook contract smoke test passed"
