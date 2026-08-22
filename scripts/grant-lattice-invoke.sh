#!/usr/bin/env bash
# Phase 4 선행 — frontend Pod 역할에 vpc-lattice-svcs:Invoke 인라인 정책 부여
#
#   bash scripts/grant-lattice-invoke.sh          # 계획만 출력 (기본, 변경 없음)
#   bash scripts/grant-lattice-invoke.sh --apply  # 실제 적용
#
# 대상 역할은 .env 의 FRONTEND_IAM_ROLE_ARN, 비어 있으면
# '${APP_NAMESPACE}/frontend' SA 어노테이션에서 자동 조회합니다.
#
# 주의: IAM 역할 정책을 변경합니다. 동명의 인라인 정책이 있으면 덮어씁니다.
#       호출자 IAM 권한과 서비스 측 IAMAuthPolicy 는 독립적으로 이중 적용되므로,
#       이 권한만으로는 접근이 열리지 않습니다(Auth Policy 의 Principal 이어야 함).
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

APPLY=0
[ "${1:-}" = "--apply" ] && APPLY=1

ROLE_ARN="$(resolve_frontend_role_arn)" || {
  echo "ERROR: frontend 역할 ARN 을 확인할 수 없습니다." >&2
  echo "       .env 의 FRONTEND_IAM_ROLE_ARN 을 채우거나 IRSA 를 먼저 생성하세요" >&2
  echo "       (bash appmesh/create-irsa.sh)" >&2
  exit 1
}
ROLE_NAME="${ROLE_ARN##*/}"

POLICY_DOC=$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": "vpc-lattice-svcs:Invoke",
      "Resource": "${LATTICE_INVOKE_RESOURCE}"
    }
  ]
}
EOF
)

cat <<EOF
대상 역할 : $ROLE_NAME
       ARN: $ROLE_ARN
정책 이름 : $LATTICE_INVOKE_POLICY_NAME
정책 내용 :
$POLICY_DOC
EOF

if [ "$APPLY" -ne 1 ]; then
  echo
  echo "계획만 출력했습니다. 실제 적용하려면 --apply 를 붙여 다시 실행하세요."
  exit 0
fi

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name "$LATTICE_INVOKE_POLICY_NAME" \
  --policy-document "$POLICY_DOC"

echo
echo "적용 완료. 확인:"
echo "  aws iam get-role-policy --role-name $ROLE_NAME --policy-name $LATTICE_INVOKE_POLICY_NAME"
echo
echo "다음 단계: kubectl apply -f rendered/lattice/04-iamauthpolicy.yaml"
