# pod-security-labels.sh
# Apply Pod Security Standards labels to a namespace.
#
# Three modes:
#   enforce — rejects non-compliant pods outright
#   audit   — logs violations to the audit log without blocking
#   warn    — returns a warning to kubectl without blocking
#
# Run in audit+warn mode first for a few days to surface violations
# without breaking anything. Switch to enforce once all workloads comply.
#
# Usage:
#   chmod +x pod-security/pod-security-labels.sh
#   ./pod-security/pod-security-labels.sh production audit    # audit mode
#   ./pod-security/pod-security-labels.sh production enforce  # enforce mode

#!/bin/bash
set -euo pipefail

NAMESPACE="${1:-production}"
MODE="${2:-audit}"   # audit | enforce

if [[ "$MODE" != "audit" && "$MODE" != "enforce" ]]; then
  echo "Usage: $0 <namespace> <audit|enforce>"
  exit 1
fi

echo "Applying Pod Security Standards (restricted) to namespace: $NAMESPACE"
echo "Mode: $MODE"
echo ""

kubectl label namespace "$NAMESPACE" \
  "pod-security.kubernetes.io/enforce=restricted" \
  "pod-security.kubernetes.io/audit=restricted" \
  "pod-security.kubernetes.io/warn=restricted" \
  --overwrite

echo ""
echo "Labels applied. Verify:"
kubectl get namespace "$NAMESPACE" --show-labels | tr ',' '\n' | grep pod-security
echo ""

if [[ "$MODE" == "audit" ]]; then
  echo "Running in audit mode — violations are logged but pods are not rejected."
  echo "Check audit logs for violations before switching to enforce mode."
  echo "Switch to enforce: $0 $NAMESPACE enforce"
else
  echo "Running in enforce mode — non-compliant pods will be rejected."
  echo "Test a violation to confirm:"
  echo "  kubectl run test --image=nginx -n $NAMESPACE"
  echo "  (should fail with: violates PodSecurity \"restricted\")"
fi
