# green backend 를 Lattice 에 노출
#
# Gateway 는 lattice/01-gateway.yaml 의 것을 그대로 재사용합니다(parentRefs 참조만).
# Lattice Service 이름은 '<route>-<namespace>' 규칙이라 blue 와 충돌하지 않습니다.
#   → backend-${GREEN_NAMESPACE}
#
# 이 리소스를 만들어도 blue 는 영향을 받지 않습니다. blue 는 App Mesh/Cloud Map 만 쓰고
# 이 Route 는 green Service 만 backendRef 로 가리키기 때문입니다.
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: backend
  namespace: ${GREEN_NAMESPACE}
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
        - name: backend
          kind: Service
          port: 80
          weight: 100
---
apiVersion: application-networking.k8s.aws/v1alpha1
kind: TargetGroupPolicy
metadata:
  name: backend
  namespace: ${GREEN_NAMESPACE}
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
# 적용 후 할당된 도메인을 .env(GREEN_BACKEND_ENDPOINT)에 반영하려면 재렌더링하세요.
#   bash scripts/render.sh   # 비어 있으면 이 Route 어노테이션에서 자동 조회
