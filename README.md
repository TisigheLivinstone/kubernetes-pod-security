# Kubernetes Pod Security

Enforced Pod Security Standards (restricted profile) and Network Policy microsegmentation on a production-style EKS environment — containers cannot run as root or escalate privileges, and pods communicate only on explicitly permitted paths. Tested with both positive and negative traffic tests to validate the security controls actually work.

Companion project to [kubernetes-rbac-hardening](https://github.com/TisigheLivinstone/kubernetes-rbac-hardening). Together they form a complete Kubernetes security baseline: RBAC controls who can take actions, Pod Security controls what containers can do, Network Policies control what can talk to what.

[Full write-up and decisions →](https://www.livinstone.dev/projects/kubernetes-pod-security)

## What's in this repo

```
kubernetes-pod-security/
├── pod-security/
│   ├── pod-security-labels.sh     # apply restricted profile to a namespace (audit or enforce mode)
│   └── verify-pod-security.sh    # audit compliance — makes no changes
├── network-policies/
│   ├── default-deny-all.yaml      # block all traffic — apply this first
│   ├── allow-dns-egress.yaml      # restore DNS after default-deny — apply immediately after
│   ├── allow-ingress-to-api.yaml  # ingress controller → API pods
│   └── allow-api-to-data.yaml     # API pods → PostgreSQL in data namespace
├── examples/
│   └── compliant-deployment.yaml  # reference deployment spec with full restricted compliance
├── tests/
│   └── security-tests.sh         # validates allowed and blocked paths + Pod Security enforcement
└── .github/workflows/
    └── weekly-audit.yml           # scheduled audit every Monday → Slack notification
```

## Quick start

```bash
# 1. Apply Pod Security in audit mode first — surfaces violations without breaking anything
chmod +x pod-security/pod-security-labels.sh
./pod-security/pod-security-labels.sh production audit

# 2. Check for violations in audit logs
kubectl get events -n production | grep -i "violates PodSecurity"

# 3. Fix non-compliant pods — see examples/compliant-deployment.yaml

# 4. Switch to enforce mode
./pod-security/pod-security-labels.sh production enforce

# 5. Apply Network Policies — order matters
kubectl apply -f network-policies/default-deny-all.yaml -n production
kubectl apply -f network-policies/allow-dns-egress.yaml -n production   # apply immediately after deny
kubectl apply -f network-policies/allow-ingress-to-api.yaml
kubectl apply -f network-policies/allow-api-to-data.yaml

# 6. Run security tests
chmod +x tests/security-tests.sh
./tests/security-tests.sh production
```

## Important: apply Network Policies in order

`default-deny-all` must go first. Apply `allow-dns-egress` immediately after — without it, pods lose DNS resolution and nothing works by hostname.

## Tech

Kubernetes · AWS EKS · Pod Security Standards · Network Policies · Bash · GitHub Actions
