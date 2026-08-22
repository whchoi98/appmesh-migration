#!/usr/bin/env bash
# green backend 의 TLS 인증서 Secret 생성 (Lattice → Pod 재암호화용)
#
#   bash bluegreen/create-backend-tls-cert.sh
#
# Lattice 는 백엔드 인증서를 검증하지 않으므로 자체 서명으로 충분하고
# CA / 신뢰 번들 설정이 필요하지 않습니다. 재암호화의 목적은 전송 구간 암호화이며
# 백엔드 서버 신원 인증은 IAMAuthPolicy(SigV4) 가 담당합니다.
#
# 프로덕션에서 백엔드 인증서를 관리 체계에 넣고 싶다면 cert-manager 등으로 발급하고
# 동일한 이름(backend-tls-cert)의 kubernetes.io/tls Secret 을 만들면 됩니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

CN="backend-tls.${GREEN_NAMESPACE}.svc.cluster.local"
SECRET_NAME=backend-tls-cert
DAYS="${BACKEND_TLS_CERT_DAYS:-365}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "네임스페이스 : $GREEN_NAMESPACE"
echo "Secret       : $SECRET_NAME"
echo "CN / SAN     : $CN"
echo "유효기간     : ${DAYS}일"

openssl req -x509 -nodes -newkey rsa:2048 -days "$DAYS" \
  -keyout "$WORK/tls.key" -out "$WORK/tls.crt" \
  -subj "/CN=${CN}" \
  -addext "subjectAltName=DNS:${CN}" 2>/dev/null

kubectl create namespace "$GREEN_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f - >/dev/null

# 이미 있으면 교체 (Pod 재기동 필요)
kubectl -n "$GREEN_NAMESPACE" create secret tls "$SECRET_NAME" \
  --cert="$WORK/tls.crt" --key="$WORK/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -

echo
echo "생성 확인:"
kubectl -n "$GREEN_NAMESPACE" get secret "$SECRET_NAME" \
  -o custom-columns='NAME:.metadata.name,TYPE:.type,AGE:.metadata.creationTimestamp'
echo
echo "다음: kubectl apply -f rendered/bluegreen/07-backend-tls.yaml"
echo "      (Secret 을 교체한 경우 kubectl -n $GREEN_NAMESPACE rollout restart deploy/backend-tls)"
