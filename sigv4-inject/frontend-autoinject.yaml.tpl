# green frontend — 어노테이션 기반 자동 주입 버전
#
# bluegreen/04-frontend.yaml.tpl 과 기능은 같지만 sigv4-proxy 컨테이너 블록이 없습니다.
# 어드미션 컨트롤러가 어노테이션을 보고 사이드카를 주입합니다.
#
# 선행 조건:
#   bash sigv4-inject/install-controller.sh
#   kubectl label ns ${GREEN_NAMESPACE} sigv4-proxy-injection=enabled --overwrite
#
# 주의 — 어노테이션 위치: Deployment metadata 가 아니라 **pod template metadata** 입니다.
#        웹훅은 Pod CREATE 를 가로채므로 Pod 에 전달되는 어노테이션만 봅니다.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend-autoinject
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend-autoinject
  template:
    metadata:
      labels:
        app: frontend-autoinject
        stack: green
      annotations:
        sidecar.aws.signing-proxy/inject: "true"
        sidecar.aws.signing-proxy/host: "${GREEN_BACKEND_ENDPOINT}"
        sidecar.aws.signing-proxy/name: "vpc-lattice-svcs"
        sidecar.aws.signing-proxy/region: "${AWS_REGION}"
        # ★ 아래 둘은 컨트롤러 1.0 이미지에서 무시됩니다(502). master 빌드 필요.
        sidecar.aws.signing-proxy/unsigned-payload: "true"
        sidecar.aws.signing-proxy/upstream-url-scheme: "${SIGV4_UPSTREAM_SCHEME}"
    spec:
      serviceAccountName: frontend        # 신원은 그대로 Pod 의 IRSA
      containers:
        - name: app
          image: ${CLIENT_IMAGE}
          command: ["sleep", "infinity"]
          env:
            # ★ 주입된 프록시는 :${SIGV4_INJECT_PROXY_PORT} 에서 듣습니다(컨트롤러 하드코딩).
            #   수동 사이드카 템플릿의 8080 과 다릅니다.
            - name: BACKEND_URL
              value: http://localhost:${SIGV4_INJECT_PROXY_PORT}
            - name: CACHE_ENDPOINT
              value: cache.${GREEN_NAMESPACE}.svc.cluster.local
