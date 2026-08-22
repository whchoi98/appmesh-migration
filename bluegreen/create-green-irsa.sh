#!/usr/bin/env bash
# green 스택용 IRSA 생성
#
# blue 와 달리 Envoy 가 없으므로 AWSAppMeshEnvoyAccess / CloudMapDiscoverInstanceAccess 가
# 필요 없습니다. 호출 측(frontend)에 vpc-lattice-svcs:Invoke 만 있으면 됩니다.
# backend / cache 는 AWS API 를 쓰지 않으므로 IRSA 자체가 불필요합니다.
#
# eksctl 은 --attach-policy-arn 을 요구하므로 Invoke 권한을 관리형 정책으로 만들어 부착합니다.
# (blue 는 기존 역할에 인라인으로 붙였습니다 — scripts/grant-lattice-invoke.sh)
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

POLICY_NAME="${LATTICE_INVOKE_POLICY_NAME}Managed"
POLICY_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:policy/${POLICY_NAME}"

if ! aws iam get-policy --policy-arn "$POLICY_ARN" >/dev/null 2>&1; then
  echo "관리형 정책 생성: $POLICY_NAME (Resource=${LATTICE_INVOKE_RESOURCE})"
  aws iam create-policy --policy-name "$POLICY_NAME" --policy-document "{
    \"Version\": \"2012-10-17\",
    \"Statement\": [
      {
        \"Effect\": \"Allow\",
        \"Action\": \"vpc-lattice-svcs:Invoke\",
        \"Resource\": \"${LATTICE_INVOKE_RESOURCE}\"
      }
    ]
  }" >/dev/null
else
  echo "관리형 정책 이미 존재: $POLICY_NAME"
fi

kubectl create namespace "$GREEN_NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

eksctl create iamserviceaccount \
  --cluster "$CLUSTER_NAME" --region "$AWS_REGION" \
  --namespace "$GREEN_NAMESPACE" --name frontend \
  --attach-policy-arn "$POLICY_ARN" \
  --override-existing-serviceaccounts --approve

echo
echo "green frontend role: $(resolve_sa_role_arn "$GREEN_NAMESPACE" frontend)"
echo "다음: bash scripts/render.sh (GREEN_FRONTEND_IAM_ROLE_ARN 자동 반영)"
