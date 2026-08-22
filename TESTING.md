# Testing Guide

Step-by-step instructions to verify everything works. You can test Pod Security Standards on any cluster. Network Policy enforcement requires a CNI that supports it — on EKS you need to enable the Network Policy controller or use Calico.

---

## Part 1 — Test Pod Security Standards (any cluster)

### 1.1 — Apply in audit mode

```bash
./pod-security/pod-security-labels.sh production audit

# Confirm labels were applied
kubectl get namespace production --show-labels | tr ',' '\n' | grep pod-security
# pod-security.kubernetes.io/enforce=restricted
# pod-security.kubernetes.io/audit=restricted
# pod-security.kubernetes.io/warn=restricted
```

### 1.2 — Check for existing violations

```bash
# Look for pods that would fail under the restricted profile
kubectl get events -n production --field-selector reason=FailedCreate | grep -i "violates"

# Or check audit logs
kubectl get pods -n production -o yaml | grep -i "privileged\|runAsRoot"
```

### 1.3 — Fix non-compliant pods

Use `examples/compliant-deployment.yaml` as a reference. The most common fixes are:

**Missing runAsNonRoot:**
```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 1000
```

**Missing seccompProfile:**
```yaml
securityContext:
  seccompProfile:
    type: RuntimeDefault
```

**readOnlyRootFilesystem breaks the app:**
```yaml
# Mount writable volumes for what the app legitimately needs
volumeMounts:
- name: tmp
  mountPath: /tmp
volumes:
- name: tmp
  emptyDir: {}
```

### 1.4 — Switch to enforce mode

```bash
./pod-security/pod-security-labels.sh production enforce
```

Test it — try creating a non-compliant pod, it should be rejected:

```bash
kubectl run test-privileged --image=nginx -n production
# Expected: Error from server (Forbidden): pods "test-privileged" is forbidden:
# violates PodSecurity "restricted:latest"
```

Create a compliant pod — it should succeed:

```bash
kubectl apply -f examples/compliant-deployment.yaml
```

### 1.5 — Run the verification script

```bash
./pod-security/verify-pod-security.sh production
# Expected: all checks pass
```

---

## Part 2 — Test Network Policies

### 2.1 — Enable Network Policy enforcement on EKS

**This step is critical and easy to miss.** Creating NetworkPolicy objects and actually enforcing network isolation are two different things. On EKS, the AWS VPC CNI must have its Network Policy capability explicitly enabled — otherwise policies exist in the cluster but have no effect on traffic.

```bash
# Enable Network Policy enforcement on the VPC CNI
aws eks update-addon \
  --cluster-name YOUR_CLUSTER_NAME \
  --addon-name vpc-cni \
  --configuration-values '{"enableNetworkPolicy": "true"}'

# Confirm the network policy controller is running
kubectl get pods -n kube-system | grep network-policy
```

Wait for the controller pod to show as Running before applying any NetworkPolicy resources. If you skip this step, all the policies will apply without error but traffic will not actually be blocked — which is worse than an error because you won't know.

Alternatively, install Calico for more advanced policy capabilities:

```bash
kubectl apply -f https://raw.githubusercontent.com/projectcalico/calico/v3.26.0/manifests/calico.yaml
```

### 2.2 — Apply Network Policies in order

```bash
# 1. Deny everything first
kubectl apply -f network-policies/default-deny-all.yaml -n production

# 2. Restore DNS immediately — without this pods cannot resolve hostnames
kubectl apply -f network-policies/allow-dns-egress.yaml -n production

# 3. Add specific allow rules
kubectl apply -f network-policies/allow-ingress-to-api.yaml
kubectl apply -f network-policies/allow-api-to-data.yaml
```

### 2.3 — Verify allowed paths work

```bash
# Ingress controller → API pods (should succeed)
kubectl exec -it <ingress-pod> -n ingress-nginx -- \
  curl http://api.production:3000/healthz
# Expected: 200 OK

# API pod → PostgreSQL in data namespace (should succeed)
kubectl exec -it <api-pod> -n production -- \
  nc -zv postgres.data 5432
# Expected: Connection succeeded
```

### 2.4 — Verify blocked paths are blocked

```bash
# Worker pod → monitoring namespace (should fail)
kubectl exec -it <worker-pod> -n production -- \
  curl http://prometheus.monitoring:9090
# Expected: Connection timed out (blocked by NetworkPolicy)

# Direct pod to pod cross-namespace without a policy (should fail)
kubectl exec -it <api-pod> -n production -- \
  curl http://some-other-service.other-namespace:8080
# Expected: Connection timed out
```

### 2.5 — Confirm DNS still works

```bash
# DNS should work after allow-dns-egress.yaml is applied
kubectl exec -it <api-pod> -n production -- nslookup kubernetes.default.svc.cluster.local
# Expected: returns an IP address
```

---

## Troubleshooting

**Pods rejected after applying enforce mode**
```bash
# See why the pod was rejected
kubectl describe pod <pod-name> -n production
# Look for: "violates PodSecurity" in the Events section
```

**Network Policies not blocking traffic**
```bash
# Confirm your CNI is enforcing policies
kubectl get pods -n kube-system | grep -i "calico\|network-policy"

# Check if the policy was applied
kubectl get networkpolicies -n production
kubectl describe networkpolicy default-deny-all -n production
```

**DNS broken after default-deny-all**
```bash
# Apply the DNS allow policy
kubectl apply -f network-policies/allow-dns-egress.yaml -n production

# Test DNS
kubectl exec -it <pod> -n production -- nslookup kubernetes.default
```
