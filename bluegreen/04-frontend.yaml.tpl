# green frontend — Envoy 대신 sigv4-proxy. green backend 를 Lattice 로 호출합니다.
#
# 엔드포인트는 green 배포 스펙에 박혀 있습니다. 이것이 blue/green 의 핵심입니다.
# blue 가 쓰는 이름(backend.${CLOUDMAP_NAMESPACE})을 재사용하지 않으므로
# blue 의 DNS 레코드를 바꿀 이유가 없고, 따라서 DNS stale 구간이 발생하지 않습니다.
#
# 애플리케이션이 바꿔야 하는 것은 베이스 URL 하나입니다.
#   http://backend.${CLOUDMAP_NAMESPACE}/  →  http://localhost:8080/
# 대상 도메인은 sigv4-proxy 의 --host 가 들고 있으므로 앱은 Host 헤더를 세팅하지 않습니다.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
        stack: green
    spec:
      serviceAccountName: frontend
      containers:
        - name: app
          image: ${CLIENT_IMAGE}
          command: ["sleep", "infinity"]
          env:
            - name: BACKEND_URL
              value: http://localhost:8080
            - name: CACHE_ENDPOINT
              value: cache.${GREEN_NAMESPACE}.svc.cluster.local
        - name: sigv4-proxy
          image: ${SIGV4_PROXY_IMAGE}
          args:
            - --name
            - vpc-lattice-svcs
            - --region
            - ${AWS_REGION}
            - --host
            - ${GREEN_BACKEND_ENDPOINT}
            - --unsigned-payload
            # Gateway 의 https 리스너로 보냅니다(mTLS 전송 암호화 대체).
            - --upstream-url-scheme
            - ${SIGV4_UPSTREAM_SCHEME}
            - --log-failed-requests
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
  namespace: ${GREEN_NAMESPACE}
spec:
  selector:
    app: frontend
  ports:
    - port: 80
