#!/usr/bin/env bash
# App Mesh Controller + Cloud Map 네임스페이스 설치 (Phase 1)
# 설정값은 ../.env 에서 읽습니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

echo "cluster=$CLUSTER_NAME region=$AWS_REGION vpc=$VPC_ID cloudmap=$CLOUDMAP_NAMESPACE"

# 1) App Mesh Controller CRD + Helm 설치 (IRSA는 eksctl cluster.yaml에서 생성됨)
helm repo add eks https://aws.github.io/eks-charts 2>/dev/null || true
helm repo update eks

kubectl apply -k "github.com/aws/eks-charts/stable/appmesh-controller/crds?ref=master"
kubectl create namespace appmesh-system --dry-run=client -o yaml | kubectl apply -f -

helm upgrade --install appmesh-controller eks/appmesh-controller \
  --namespace appmesh-system \
  --set region="$AWS_REGION" \
  --set serviceAccount.create=false \
  --set serviceAccount.name=appmesh-controller

# 2) Cloud Map 프라이빗 DNS 네임스페이스 생성 (이미 있으면 스킵)
EXISTING=$(aws servicediscovery list-namespaces --region "$AWS_REGION" \
  --query "Namespaces[?Name=='${CLOUDMAP_NAMESPACE}'].Id" --output text)
if [ -z "$EXISTING" ]; then
  aws servicediscovery create-private-dns-namespace \
    --name "$CLOUDMAP_NAMESPACE" --vpc "$VPC_ID" --region "$AWS_REGION"
  echo "Cloud Map namespace '${CLOUDMAP_NAMESPACE}' 생성 요청됨 (전파까지 1-2분)"
else
  echo "Cloud Map namespace '${CLOUDMAP_NAMESPACE}' 이미 존재: $EXISTING"
fi

kubectl -n appmesh-system rollout status deploy/appmesh-controller --timeout=180s

cat <<EOF

Done.

다음 단계:
  1) 데모 앱용 IRSA 생성
       bash appmesh/create-irsa.sh
  2) 매니페스트 렌더링 후 적용
       bash scripts/render.sh
       kubectl apply -f rendered/appmesh/00-mesh.yaml
       kubectl apply -f rendered/appmesh/01-backend-http.yaml
       kubectl apply -f rendered/appmesh/02-cache-tcp.yaml
       kubectl apply -f rendered/appmesh/03-frontend.yaml

주의: 마이그레이션 전에 Cloud Map 서비스의 DNS TTL 을
      ${CLOUDMAP_DNS_TTL}s 로 하향하세요 (기본 300s → 전환 시 최대 5분 DNS stale).
EOF
