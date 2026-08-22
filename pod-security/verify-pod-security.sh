#!/bin/bash
# verify-pod-security.sh
# Checks all running pods in a namespace against the restricted profile.
# Safe to run — makes no changes.
#
# Usage:
#   chmod +x pod-security/verify-pod-security.sh
#   ./pod-security/verify-pod-security.sh production

set -euo pipefail

NAMESPACE="${1:-production}"
PASS=0
FAIL=0

pass() { echo "  ✅ $1"; PASS=$((PASS+1)); }
fail() { echo "  ❌ $1"; FAIL=$((FAIL+1)); }
section() { echo ""; echo "── $1 ──"; }

echo "============================================"
echo "  Pod Security Audit — namespace: $NAMESPACE"
echo "  $(date)"
echo "============================================"

# Check namespace labels
section "Namespace labels"
ENFORCE=$(kubectl get namespace "$NAMESPACE" \
  -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>/dev/null || echo "missing")
AUDIT=$(kubectl get namespace "$NAMESPACE" \
  -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/audit}' 2>/dev/null || echo "missing")

[ "$ENFORCE" = "restricted" ] && pass "enforce=restricted" || fail "enforce label missing or not restricted (got: $ENFORCE)"
[ "$AUDIT" = "restricted" ]   && pass "audit=restricted"   || fail "audit label missing or not restricted (got: $AUDIT)"

# Check pods for security context compliance
section "Pod security contexts"
PODS=$(kubectl get pods -n "$NAMESPACE" -o jsonpath='{.items[*].metadata.name}')

for POD in $PODS; do
  # Check runAsNonRoot
  RUN_AS_NON_ROOT=$(kubectl get pod "$POD" -n "$NAMESPACE" \
    -o jsonpath='{.spec.securityContext.runAsNonRoot}' 2>/dev/null || echo "false")

  # Check automount token
  AUTOMOUNT=$(kubectl get pod "$POD" -n "$NAMESPACE" \
    -o jsonpath='{.spec.automountServiceAccountToken}' 2>/dev/null || echo "true")

  [ "$RUN_AS_NON_ROOT" = "true" ] && pass "$POD: runAsNonRoot=true" \
                                   || fail "$POD: runAsNonRoot not set"

  [ "$AUTOMOUNT" = "false" ] && pass "$POD: automountServiceAccountToken=false" \
                              || fail "$POD: token automounting still enabled"
done

# Summary
echo ""
echo "============================================"
echo "  Results: $PASS passed, $FAIL failed"
echo "============================================"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
