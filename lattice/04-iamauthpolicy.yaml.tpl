# Phase 4 — mTLS -> SigV4/IAM 전환: backend 서비스에 IAM 인증 강제
#
# 적용하면 Lattice Service 의 authType 이 NONE -> AWS_IAM 으로 전환됩니다.
# 단계적 적용 권장: 1) 정책 없이 트래픽 전환 검증 -> 2) sigv4-proxy 투입
#                   -> 3) 본 정책 적용 -> 4) Principal/Condition 축소
#
# 선행 조건: frontend 역할에 vpc-lattice-svcs:Invoke 권한이 있어야 합니다.
#   bash scripts/grant-lattice-invoke.sh
#
# Principal 은 frontend Pod 의 IAM Role(IRSA) 입니다. .env 의 FRONTEND_IAM_ROLE_ARN 이
# 비어 있으면 render.sh 가 'kubectl -n ${APP_NAMESPACE} get sa frontend' 어노테이션에서
# 자동 조회합니다. 따라서 IRSA 생성(appmesh/create-irsa.sh) 이후에 렌더링해야 합니다.
apiVersion: application-networking.k8s.aws/v1alpha1
kind: IAMAuthPolicy
metadata:
  name: backend-auth
  namespace: ${APP_NAMESPACE}
spec:
  targetRef:
    group: gateway.networking.k8s.io
    kind: HTTPRoute
    name: backend
  policy: |
    {
      "Version": "2012-10-17",
      "Statement": [
        {
          "Effect": "Allow",
          "Principal": {
            "AWS": "${FRONTEND_IAM_ROLE_ARN}"
          },
          "Action": "vpc-lattice-svcs:Invoke",
          "Resource": "*",
          "Condition": {
            "StringEquals": {
              "vpc-lattice-svcs:SourceVpc": "${VPC_ID}"
            }
          }
        }
      ]
    }
