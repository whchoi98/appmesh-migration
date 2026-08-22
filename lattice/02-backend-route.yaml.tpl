# backend(HTTP) 변환본
#   VirtualService + VirtualRouter + Route  ->  HTTPRoute
#   VirtualNode(+Cloud Map) 헬스체크         ->  TargetGroupPolicy
#
# Gateway 는 01-gateway.yaml 에서만 정의합니다. 여기서는 parentRefs 로 참조만 합니다.
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  parentRefs:
    # 두 리스너에 모두 붙입니다. http 는 전환 초기 검증용, https 가 운영 경로입니다.
    # https 만 남기려면 아래 http 항목을 제거하세요(평문 접근 차단).
    - name: ${SERVICE_NETWORK_NAME}
      namespace: ${LATTICE_SYSTEM_NAMESPACE}
      sectionName: http
    - name: ${SERVICE_NETWORK_NAME}
      namespace: ${LATTICE_SYSTEM_NAMESPACE}
      sectionName: https
  rules:
    - matches:
        - path: { type: PathPrefix, value: / }
      backendRefs:
        - name: backend                # k8s Service -> Lattice Target Group
          kind: Service
          port: 80
          weight: 100                  # App Mesh weightedTargets 그대로 이관 가능
---
apiVersion: application-networking.k8s.aws/v1alpha1
kind: TargetGroupPolicy
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  targetRef:
    group: ""
    kind: Service
    name: backend
  protocol: HTTP
  protocolVersion: HTTP1
  healthCheck:
    enabled: true
    path: /
    port: 80
    protocol: HTTP
    healthyThresholdCount: 2
    unhealthyThresholdCount: 3
    intervalSeconds: 5
    timeoutSeconds: 2
# 할당된 Lattice 도메인 확인:
#   kubectl -n ${APP_NAMESPACE} get httproute backend \
#     -o jsonpath='{.metadata.annotations.application-networking\.k8s\.aws/lattice-assigned-domain-name}'
#
# cache(TCP/redis)는 이 HTTP 리스너로 전환할 수 없습니다. 05-cache-tlsroute.yaml 및
# MIGRATION-GUIDE Phase 5 의 결론을 참고하세요.
