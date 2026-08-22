# green backend 에 IAM 인증 강제 (mTLS 대체)
#
# Principal 은 green frontend 의 IAM Role 입니다. blue 의 역할이 아닙니다.
# 즉 blue 를 그대로 두고도 green 쪽 인가를 독립적으로 조일 수 있습니다.
#
# 선행: green frontend 역할에 vpc-lattice-svcs:Invoke 필요
#   bash bluegreen/create-green-irsa.sh   (권한 포함 생성)
apiVersion: application-networking.k8s.aws/v1alpha1
kind: IAMAuthPolicy
metadata:
  name: backend-auth
  namespace: ${GREEN_NAMESPACE}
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
            "AWS": "${GREEN_FRONTEND_IAM_ROLE_ARN}"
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
