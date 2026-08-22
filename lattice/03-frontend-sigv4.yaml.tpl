# Phase 3 — 전환 지점: Envoy 사이드카 제거, sigv4-proxy 사이드카로 SigV4 서명
#
# 신원: Phase 1에서 만든 ${APP_NAMESPACE}/frontend IRSA SA를 그대로 재사용합니다.
#       (mTLS의 "인증서 SAN 신원" → "Pod IAM Role 신원"으로 치환되는 지점)
#
# 애플리케이션이 바꿔야 하는 것은 **베이스 URL 하나**입니다.
#   http://backend.${CLOUDMAP_NAMESPACE}/  →  http://localhost:8080/
# --host 로 대상을 프록시에 고정하므로 앱이 Host 헤더를 세팅할 필요가 없습니다.
# 서명·자격증명은 코드에 등장하지 않습니다(IRSA 자격증명을 프록시가 SDK 체인으로 획득).
#
# 적용 전 네임스페이스의 사이드카 주입을 먼저 중지하세요:
#   kubectl label ns ${APP_NAMESPACE} appmesh.k8s.aws/sidecarInjectorWebhook=disabled --overwrite
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: ${APP_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      serviceAccountName: frontend
      containers:
        - name: app
          image: ${CLIENT_IMAGE}
          command: ["sleep", "infinity"]
          env:
            # 앱은 이 값만 알면 됩니다. 대상 도메인은 프록시가 들고 있습니다.
            - name: BACKEND_URL
              value: http://localhost:8080
        - name: sigv4-proxy
          image: ${SIGV4_PROXY_IMAGE}
          args:
            - --name
            - vpc-lattice-svcs        # SigV4 서명 대상 서비스명
            - --region
            - ${AWS_REGION}
            # 프록시가 전달할 대상을 고정 → 앱은 Host 헤더 불필요
            # 커스텀 도메인을 쓰면서 서명 호스트를 따로 지정해야 하면 --sign-host 를 씁니다
            - --host
            - ${BACKEND_ENDPOINT}
            - --unsigned-payload      # 스트리밍/바디 해시 이슈 회피
            # upstream 스킴은 Gateway 리스너와 반드시 일치해야 합니다.
            #   https 리스너(기본) → https   /   http:80 리스너 → http
            # 불일치 시 서명은 성공하고 프록시 단계에서 502 가 되므로 로그를 봐야 보입니다.
            - --upstream-url-scheme
            - ${SIGV4_UPSTREAM_SCHEME}
            - --log-failed-requests
          ports:
            - containerPort: 8080
