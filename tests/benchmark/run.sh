#!/bin/bash
set -e

cd "$HOME/bos-kubernetes-lab"

DIR="results/benchmark/$(date +%Y%m%d_%H%M%S)"
mkdir -p "$DIR"


# Удаляем тестовые ресурсы после завершения
cleanup() {
  kubectl delete validatingadmissionpolicybinding bos-bench-hostnetwork-binding --ignore-not-found >/dev/null 2>&1 || true
  kubectl delete validatingadmissionpolicy bos-bench-hostnetwork --ignore-not-found >/dev/null 2>&1 || true

  kubectl delete bosbenchhostnetwork bos-bench-hostnetwork --ignore-not-found >/dev/null 2>&1 || true
  kubectl delete constrainttemplate bosbenchhostnetwork --ignore-not-found >/dev/null 2>&1 || true

  kubectl delete validatingpolicy bos-bench-hostnetwork --ignore-not-found >/dev/null 2>&1 || true

  kill "$PROXY_PID" 2>/dev/null || true
  kubectl delete namespace bos-benchmark --ignore-not-found --wait=false >/dev/null 2>&1 || true
}


# Проверяем, разрешается или запрещается опасный Pod
check() {
  expected="$1"

  for i in {1..15}; do
    if output=$(kubectl create --dry-run=server -f tests/benchmark/unsafe.yaml 2>&1); then
      if [ "$expected" = "allow" ]; then
        return 0
      fi
    elif [ "$expected" = "deny" ] && [[ "$output" == *"bench: hostNetwork forbidden"* ]]; then
      return 0
    fi

    sleep 2
  done

  echo "Policy verification failed ($expected): $output"
  exit 1
}


# Подготовка
if kubectl get namespace bos-benchmark >/dev/null 2>&1; then
  echo "Namespace bos-benchmark already exists. Check it before running."
  exit 1
fi

kubectl get --raw=/readyz >/dev/null
kubectl create namespace bos-benchmark
kubectl label namespace bos-benchmark bos-bench=enabled

kubectl proxy --port=18081 > "$DIR/proxy.log" 2>&1 &
PROXY_PID=$!

trap cleanup EXIT

sleep 2
kill -0 "$PROXY_PID"
curl -fsS http://127.0.0.1:18081/version >/dev/null


# 1. Без наших политик
echo "=== Baseline ==="
check allow
python3 tests/benchmark/bench.py baseline "$DIR"


# 2. Kubernetes VAP
echo "=== VAP ==="
kubectl apply -f policies/benchmark/vap-hostnetwork.yaml

check deny
python3 tests/benchmark/bench.py vap "$DIR"

kubectl delete validatingadmissionpolicybinding bos-bench-hostnetwork-binding
kubectl delete validatingadmissionpolicy bos-bench-hostnetwork
check allow


# 3. Gatekeeper
echo "=== Gatekeeper ==="
kubectl apply -f policies/benchmark/gatekeeper-template.yaml

for i in {1..20}; do
  if kubectl apply -f policies/benchmark/gatekeeper-constraint.yaml; then
    break
  fi
  sleep 2
done

check deny
python3 tests/benchmark/bench.py gatekeeper "$DIR"

kubectl delete bosbenchhostnetwork bos-bench-hostnetwork
kubectl delete constrainttemplate bosbenchhostnetwork
check allow


# 4. Kyverno
echo "=== Kyverno ==="
kubectl apply -f policies/benchmark/kyverno-hostnetwork.yaml

check deny
python3 tests/benchmark/bench.py kyverno "$DIR"

kubectl delete validatingpolicy bos-bench-hostnetwork
check allow


# Результаты
echo "=== Results ==="
python3 tests/benchmark/bench.py summary "$DIR"

echo "Saved in: $DIR"
