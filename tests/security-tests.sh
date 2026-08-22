#!/bin/bash
# security-tests.sh
# Validates both permitted and blocked traffic paths and Pod Security enforcement.
# Run after applying all policies.
#
# What this tests:
#   ✅ Allowed paths succeed
#   ❌ Blocked paths are actually blocked
#   ❌ Non-compliant pods are rejected
#
# Usage:
#   chmod +x tests/security-tests.sh
#   ./tests/security-tests.sh
#
# Prerequisites:
#   - kubectl configured against your cluster
#   - jq installed
#   - All network policies and pod security labels applied

set -euo pipefail

NAMESPACE="${1:-production}"
PASS=0
FAIL=0
SKIP=0

pass()  { echo "  ✅ $1"; PASS=$((PASS+1)); }
fail()  { echo "  ❌ $1"; FAIL=$((FAIL+1)); }
skip()  { echo "  ⏭  $1 (skipped — pod not found)"; SKIP=$((SKIP+1)); }
section() { echo ""; echo "── $1 ──"; }

echo "============================================"
echo "  Kubernetes Security Tests"
echo "  Namespace: $NAMESPACE"
echo "  $(date)"
echo "============================================"

# ── Pod Security Standards ──────────────────────────────────────────────────
section "Pod Security Standards"

# Check enforce label is set to restricted
ENFORCE=$(kubectl get namespace "$NAMESPACE" \
  -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}' 2>/dev/null || echo "missing")
[ "$ENFORCE" = "restricted" ] \
  && pass "enforce=restricted label present on namespace" \
  || fail "enforce label missing or not restricted (got: $ENFORCE)"

# Test 1: Privileged pod should be REJECTED
echo ""
echo "  Testing: privileged pod → should be rejected"
RESULT=$(kubectl run test-privileged \
  --image=nginx:alpine \
  --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"test","image":"nginx:alpine","securityContext":{"privileged":true}}]}}' \
  -n "$NAMESPACE" 2>&1 || true)

if echo "$RESULT" | grep -q "violates PodSecurity"; then
  pass "Privileged pod rejected by Pod Security"
  kubectl delete pod test-privileged -n "$NAMESPACE" --ignore-not-found=true 2>/dev/null || true
else
  fail "Privileged pod was NOT rejected — Pod Security may not be enforcing"
fi

# Test 2: Root container should be REJECTED
echo ""
echo "  Testing: root container → should be rejected"
RESULT=$(kubectl run test-root \
  --image=nginx:alpine \
  --restart=Never \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":false,"runAsUser":0},"containers":[{"name":"test","image":"nginx:alpine","securityContext":{"allowPrivilegeEscalation":true}}]}}' \
  -n "$NAMESPACE" 2>&1 || true)

if echo "$RESULT" | grep -q "violates PodSecurity\|forbidden"; then
  pass "Root container rejected by Pod Security"
  kubectl delete pod test-root -n "$NAMESPACE" --ignore-not-found=true 2>/dev/null || true
else
  fail "Root container was NOT rejected"
fi

# Test 3: Compliant pod should be ACCEPTED
echo ""
echo "  Testing: compliant pod → should be accepted"
cat <<EOF | kubectl apply -f - -n "$NAMESPACE" > /dev/null 2>&1 && \
  pass "Compliant pod accepted" || fail "Compliant pod rejected — check security context"
apiVersion: v1
kind: Pod
metadata:
  name: test-compliant
spec:
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    seccompProfile:
      type: RuntimeDefault
  containers:
  - name: test
    image: nginx:alpine
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities:
        drop: ["ALL"]
    volumeMounts:
    - name: tmp
      mountPath: /tmp
  volumes:
  - name: tmp
    emptyDir: {}
EOF
kubectl delete pod test-compliant -n "$NAMESPACE" --ignore-not-found=true 2>/dev/null || true

# ── Network Policies ─────────────────────────────────────────────────────────
section "Network Policies"

# Check default-deny exists
DENY=$(kubectl get networkpolicy default-deny-all -n "$NAMESPACE" \
  -o jsonpath='{.metadata.name}' 2>/dev/null || echo "missing")
[ "$DENY" = "default-deny-all" ] \
  && pass "default-deny-all NetworkPolicy exists" \
  || fail "default-deny-all NetworkPolicy is missing"

# Get a running API pod for network tests
API_POD=$(kubectl get pods -n "$NAMESPACE" -l app=api \
  -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")
WORKER_POD=$(kubectl get pods -n "$NAMESPACE" -l app=worker \
  -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")

echo ""

if [ -z "$API_POD" ]; then
  skip "API pod not found — skipping network path tests (deploy api pods first)"
else
  # Test: API → PostgreSQL on port 5432 (should SUCCEED)
  echo "  Testing: API → PostgreSQL:5432 → should be allowed"
  RESULT=$(kubectl exec "$API_POD" -n "$NAMESPACE" -- \
    nc -zv postgres.data 5432 2>&1 || true)
  if echo "$RESULT" | grep -q "succeeded\|open"; then
    pass "API → PostgreSQL:5432 is allowed"
  else
    fail "API → PostgreSQL:5432 is blocked — check allow-api-to-data.yaml"
  fi

  # Test: API → random namespace (should FAIL)
  echo "  Testing: API → kube-system:443 → should be blocked"
  RESULT=$(kubectl exec "$API_POD" -n "$NAMESPACE" -- \
    timeout 5 nc -zv kubernetes.default 443 2>&1 || true)
  if echo "$RESULT" | grep -q "timed out\|refused\|cannot"; then
    pass "API → kube-system is blocked"
  else
    fail "API → kube-system is NOT blocked — NetworkPolicy may not be enforcing"
  fi
fi

if [ -z "$WORKER_POD" ]; then
  skip "Worker pod not found — skipping worker network tests"
else
  # Test: Worker → Prometheus (should FAIL)
  echo "  Testing: Worker → prometheus.monitoring:9090 → should be blocked"
  RESULT=$(kubectl exec "$WORKER_POD" -n "$NAMESPACE" -- \
    timeout 5 nc -zv prometheus.monitoring 9090 2>&1 || true)
  if echo "$RESULT" | grep -q "timed out\|refused\|cannot"; then
    pass "Worker → Prometheus is blocked"
  else
    fail "Worker → Prometheus is NOT blocked"
  fi

  # Test: Worker → PostgreSQL (should FAIL — only API is allowed)
  echo "  Testing: Worker → PostgreSQL:5432 → should be blocked"
  RESULT=$(kubectl exec "$WORKER_POD" -n "$NAMESPACE" -- \
    timeout 5 nc -zv postgres.data 5432 2>&1 || true)
  if echo "$RESULT" | grep -q "timed out\|refused\|cannot"; then
    pass "Worker → PostgreSQL is blocked (only API allowed)"
  else
    fail "Worker → PostgreSQL is NOT blocked"
  fi
fi

# Test: DNS works after default-deny
section "DNS (must work after default-deny)"
if [ -n "$API_POD" ]; then
  RESULT=$(kubectl exec "$API_POD" -n "$NAMESPACE" -- \
    nslookup kubernetes.default.svc.cluster.local 2>&1 || true)
  if echo "$RESULT" | grep -q "Address\|server"; then
    pass "DNS resolution works (allow-dns-egress.yaml is applied)"
  else
    fail "DNS is broken — apply network-policies/allow-dns-egress.yaml"
  fi
else
  skip "No pod available for DNS test"
fi

# ── Summary ───────────────────────────────────────────────────────────────────
echo ""
echo "============================================"
echo "  Results: $PASS passed · $FAIL failed · $SKIP skipped"
echo "============================================"

if [ "$FAIL" -gt 0 ]; then
  echo ""
  echo "  Some tests failed. Check the output above and:"
  echo "  1. Confirm Pod Security labels are applied:  kubectl get ns $NAMESPACE --show-labels"
  echo "  2. Confirm NetworkPolicies exist:            kubectl get netpol -n $NAMESPACE"
  echo "  3. Confirm CNI is enforcing NetworkPolicies: kubectl get pods -n kube-system | grep network"
  exit 1
fi

exit 0
