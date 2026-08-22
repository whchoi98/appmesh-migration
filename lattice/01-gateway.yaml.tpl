# Mesh -> Gateway (= Lattice Service Network)
#
# 이 파일이 Gateway '${SERVICE_NETWORK_NAME}' 의 **유일한 정의**입니다.
# 다른 매니페스트(HTTPRoute/TLSRoute)는 parentRefs 로만 이 Gateway 를 참조합니다.
# 리스너를 추가·변경할 일이 있으면 반드시 이 파일만 수정하세요.
#
# 리스너 구성
#   http  (${LATTICE_HTTP_PORT})  : 평문. 전환 초기 경로 검증용
#   https (${LATTICE_HTTPS_PORT}) : **mTLS 의 전송 암호화 대체 경로.** 운영 기본값
#   tls   (${LATTICE_TLS_PASSTHROUGH_PORT}) : TLSRoute(Passthrough) 용 — Phase 5 실험용.
#           SNI 기반 라우팅이며 SigV4 는 적용되지 않습니다.
#           사용하지 않아도 리스너만 남아 있는 상태는 무해합니다.
#
# ── HTTPS 리스너와 인증서 ────────────────────────────────────────────────────
# ACM 인증서는 **필요하지 않습니다.** certificateRefs 는 Gateway API 스펙 요건일 뿐
# 컨트롤러가 사용하지 않으며, Lattice 가 자기 생성 FQDN 에 관리형 인증서를 자동 발급합니다.
# 실측 확인: customDomainName=null, certificateArn=null 로 HTTPS 리스너 생성 + SigV4 200.
#
# certificateRefs 를 생략하면 CRD 가 거부합니다:
#   spec.listeners[N].tls: Invalid value: "object": no such key: certificateRefs
#     evaluating rule: certificateRefs or options must be specified when mode is Terminate
#
# 커스텀 도메인을 쓸 때만 ACM 인증서(BYOC)가 필요합니다:
#       options:
#         application-networking.k8s.aws/certificate-arn: arn:aws:acm:...:certificate/...
#   또는 HTTPRoute 의 hostnames 와 일치하는 ACM 인증서를 컨트롤러가 자동 탐색합니다.
#
# Lattice → Pod 구간까지 암호화하려면 TargetGroupPolicy 에
#   protocol: HTTPS  +  healthCheck.protocol: HTTPS   (둘 다 필요.
#   헬스체크 기본값이 HTTP 라 누락하면 타겟이 영구히 UNHEALTHY)
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: ${SERVICE_NETWORK_NAME}        # = Mesh '${MESH_NAME}'
  namespace: ${LATTICE_SYSTEM_NAMESPACE}
spec:
  gatewayClassName: ${GATEWAY_CLASS_NAME}
  listeners:
    - name: http
      protocol: HTTP
      port: ${LATTICE_HTTP_PORT}
      allowedRoutes:
        namespaces:
          from: All
    - name: https
      protocol: HTTPS
      port: ${LATTICE_HTTPS_PORT}
      tls:
        mode: Terminate
        certificateRefs:
          - name: unused        # 스펙상 필수, 컨트롤러는 무시 (관리형 인증서 사용)
      allowedRoutes:
        namespaces:
          from: All
    - name: tls
      protocol: TLS
      port: ${LATTICE_TLS_PASSTHROUGH_PORT}
      tls:
        mode: Passthrough
      allowedRoutes:
        namespaces:
          from: All
