#!/usr/bin/env bash
# AWS Gateway API Controller (VPC Lattice) 설치 — Phase 2
# 설정값은 ../.env 에서 읽습니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

echo "cluster=$CLUSTER_NAME region=$AWS_REGION vpc=$VPC_ID"
echo "gateway-api=$GATEWAY_API_VERSION ($GATEWAY_API_CHANNEL) controller=$LATTICE_CHART_VERSION"

# 1) Gateway API CRD 설치
#    TLSRoute(Phase 5)를 쓰려면 experimental 채널이 필요합니다. standard 채널에는 없습니다.
kubectl apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/${GATEWAY_API_CHANNEL}-install.yaml"

# 2) 컨트롤러용 IAM 정책 (없으면 생성)
POLICY_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:policy/${LATTICE_CONTROLLER_POLICY_NAME}"
if ! aws iam get-policy --policy-arn "$POLICY_ARN" >/dev/null 2>&1; then
  curl -sSL https://raw.githubusercontent.com/aws/aws-application-networking-k8s/main/files/controller-installation/recommended-inline-policy.json \
    -o /tmp/lattice-policy.json
  aws iam create-policy --policy-name "$LATTICE_CONTROLLER_POLICY_NAME" \
    --policy-document file:///tmp/lattice-policy.json
fi

# 3) IRSA 서비스어카운트 생성
eksctl create iamserviceaccount \
  --cluster "$CLUSTER_NAME" --region "$AWS_REGION" \
  --namespace "$LATTICE_SYSTEM_NAMESPACE" \
  --name gateway-api-controller \
  --attach-policy-arn "$POLICY_ARN" \
  --override-existing-serviceaccounts --approve

# 4) 컨트롤러 설치 (defaultServiceNetwork: 서비스 네트워크 자동 생성 + VPC 연결)
aws ecr-public get-login-password --region us-east-1 \
  | helm registry login --username AWS --password-stdin public.ecr.aws
helm upgrade --install gateway-api-controller \
  oci://public.ecr.aws/aws-application-networking-k8s/aws-gateway-controller-chart \
  --version="$LATTICE_CHART_VERSION" \
  --namespace "$LATTICE_SYSTEM_NAMESPACE" \
  --set=serviceAccount.create=false \
  --set=serviceAccount.name=gateway-api-controller \
  --set=defaultServiceNetwork="$SERVICE_NETWORK_NAME" \
  --set=awsRegion="$AWS_REGION" \
  --set=awsAccountId="$AWS_ACCOUNT_ID" \
  --set=clusterVpcId="$VPC_ID" \
  --set=clusterName="$CLUSTER_NAME"

# 5) 보안 그룹: Lattice prefix list -> 클러스터 SG 인바운드 허용 (필수)
#    누락 시 Lattice → Pod 트래픽이 전부 타임아웃됩니다.
#    Lattice DNS 가 IPv6 link-local 로 해석되는 경우가 있어 IPv6 prefix list 도 필요합니다.
CLUSTER_SG=$(aws eks describe-cluster --name "$CLUSTER_NAME" --region "$AWS_REGION" \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' --output text)
echo "cluster SG: $CLUSTER_SG"

for PL_NAME in "com.amazonaws.${AWS_REGION}.vpc-lattice" "com.amazonaws.${AWS_REGION}.ipv6.vpc-lattice"; do
  PL_ID=$(aws ec2 describe-managed-prefix-lists --region "$AWS_REGION" \
    --filters "Name=prefix-list-name,Values=${PL_NAME}" \
    --query 'PrefixLists[0].PrefixListId' --output text)
  if [ "$PL_ID" = "None" ] || [ -z "$PL_ID" ]; then
    echo "ERROR: prefix list 를 찾지 못했습니다: $PL_NAME" >&2
    exit 1
  fi
  # 이미 등록된 규칙(Duplicate)만 무시하고, 그 외 오류는 실패로 처리
  if err=$(aws ec2 authorize-security-group-ingress --region "$AWS_REGION" \
        --group-id "$CLUSTER_SG" \
        --ip-permissions "IpProtocol=-1,PrefixListIds=[{PrefixListId=${PL_ID}}]" 2>&1); then
    echo "  허용 추가: $PL_NAME ($PL_ID)"
  elif grep -q 'InvalidPermission.Duplicate' <<<"$err"; then
    echo "  이미 허용됨: $PL_NAME ($PL_ID)"
  else
    echo "ERROR: SG 규칙 추가 실패 ($PL_NAME): $err" >&2
    exit 1
  fi
done

cat <<EOF

Done.

다음 단계:
  bash scripts/render.sh
  kubectl apply -f rendered/lattice/00-gatewayclass.yaml     # 차트가 만들어주지 않음 — 필수
  kubectl apply -f rendered/lattice/01-gateway.yaml          # Gateway 단일 정의
  kubectl apply -f rendered/lattice/02-backend-route.yaml
  kubectl get gatewayclass
  kubectl -n ${LATTICE_SYSTEM_NAMESPACE} get gateway ${SERVICE_NETWORK_NAME}
EOF
