# Phase 5 — TCP 서비스(cache/redis) 전환 시도: Lattice TLS passthrough
#   App Mesh VirtualNode listener protocol: tcp  ->  Lattice TLS_PASSTHROUGH + TLSRoute
#
# ⚠ 전제 조건: TLSRoute 는 Gateway API **experimental 채널** CRD 입니다.
#   standard 채널에는 존재하지 않아 apply 시 "no matches for kind TLSRoute" 로 실패합니다.
#   .env 의 GATEWAY_API_CHANNEL=experimental 로 컨트롤러를 설치했는지 확인하세요.
#     kubectl get crd tlsroutes.gateway.networking.k8s.io \
#       -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/channel}'   # → experimental
#
# ⚠ 결론(MIGRATION-GUIDE §5-3): 평문 redis 는 이 경로로 전환되지 않습니다.
#   TLS passthrough 자체는 정상 동작하지만 백엔드가 TLS 를 종료해야 합니다.
#   검증은 06-tls-passthrough-control.yaml 대조군으로 분리 확인했습니다.
#   실무 선택지는 (1) redis TLS 활성화 (2) Lattice 제외 후 클러스터 내부 통신 유지
#   (3) Lattice Resource Configuration 검토 입니다.
#
# Gateway 의 tls 리스너(포트 ${LATTICE_TLS_PASSTHROUGH_PORT})는 01-gateway.yaml 에 정의돼
# 있습니다. 여기서 재정의하지 않습니다.
# 참고: 443 은 HTTPS(Terminate) 리스너가 쓰므로 passthrough 는 다른 포트를 씁니다.
#       클라이언트는 <lattice-dns>:${LATTICE_TLS_PASSTHROUGH_PORT} 로 접속해야 합니다.
apiVersion: gateway.networking.k8s.io/v1alpha2
kind: TLSRoute
metadata:
  name: cache
  namespace: ${APP_NAMESPACE}
spec:
  # 라우팅은 SNI 기반입니다. 클라이언트 SNI 가 이 hostname 과 일치해야 합니다.
  # (Lattice 생성 도메인을 SNI 로 쓰면 TLS 에러 — exit code 35)
  hostnames:
    - cache.${CLOUDMAP_NAMESPACE}
  parentRefs:
    - name: ${SERVICE_NETWORK_NAME}
      namespace: ${LATTICE_SYSTEM_NAMESPACE}
      sectionName: tls
  rules:
    - backendRefs:
        - name: cache
          kind: Service
          port: 6379
---
# TCP 헬스체크는 지원되지 않습니다(HTTP/HTTPS 만). healthCheck 를 지정하면 CRD 가 거부합니다:
#   The TargetGroupPolicy "cache" is invalid: spec.healthCheck.protocol:
#     Unsupported value: "TCP": supported values: "HTTP", "HTTPS"
# 헬스체크 없이 타겟이 UNAVAILABLE(reason=HealthCheckDisabled) 로 보이지만
# 트래픽은 차단되지 않습니다(실측 확인).
apiVersion: application-networking.k8s.aws/v1alpha1
kind: TargetGroupPolicy
metadata:
  name: cache
  namespace: ${APP_NAMESPACE}
spec:
  targetRef:
    group: ""
    kind: Service
    name: cache
  protocol: TCP
