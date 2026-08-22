#!/usr/bin/env bash
# 데모 앱용 Pod별 IRSA 생성 (backend / cache / frontend)
#
# App Mesh 단계에서 Envoy 의 XDS 접근(appmesh:StreamAggregatedResources)에 필요하고,
# Lattice SigV4 전환 시 같은 신원을 그대로 재사용합니다.
# 누락되면 Envoy 가 Unauthorized 로 영구히 Ready 되지 않습니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

kubectl create namespace "$APP_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

for SA in backend cache frontend; do
  eksctl create iamserviceaccount \
    --cluster "$CLUSTER_NAME" --region "$AWS_REGION" \
    --namespace "$APP_NAMESPACE" --name "$SA" \
    --attach-policy-arn arn:aws:iam::aws:policy/AWSAppMeshEnvoyAccess \
    --attach-policy-arn arn:aws:iam::aws:policy/AWSCloudMapDiscoverInstanceAccess \
    --override-existing-serviceaccounts --approve
done

echo
echo "생성된 역할:"
kubectl -n "$APP_NAMESPACE" get sa backend cache frontend \
  -o jsonpath='{range .items[*]}  {.metadata.name}{"\t"}{.metadata.annotations.eks\.amazonaws\.com/role-arn}{"\n"}{end}'
echo
echo "frontend 역할 ARN 은 render.sh 가 자동 조회합니다 (.env 의 FRONTEND_IAM_ROLE_ARN 비워 둘 경우)."
