# green backend — TLS 를 종료하는 변형 (Lattice → Pod 구간까지 암호화)
#
# mTLS 의 전송 암호화를 완전히 대체하려면 두 구간이 모두 암호화되어야 합니다.
#   클라이언트 → Lattice : Gateway 의 https 리스너 (관리형 인증서, ACM 불필요)
#   Lattice → Pod        : TargetGroupPolicy protocol: HTTPS  ← 이 파일
#
# Lattice 는 클라이언트 TLS 를 종료한 뒤 Pod 로 갈 때 다시 TLS 를 맺습니다(re-encryption).
# Lattice 가 백엔드 인증서를 검증하지 않으므로 자체 서명으로 충분합니다.
#
# ⚠ healthCheck.protocol 도 HTTPS 로 지정해야 합니다. 기본값이 HTTP 라서
#   누락하면 헬스체크가 평문으로 나가 타겟이 영구히 UNHEALTHY 가 됩니다.
#
# 사전 준비 — 자체 서명 인증서 Secret:
#   openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
#     -keyout /tmp/btls.key -out /tmp/btls.crt \
#     -subj "/CN=backend-tls.${GREEN_NAMESPACE}.svc.cluster.local" \
#     -addext "subjectAltName=DNS:backend-tls.${GREEN_NAMESPACE}.svc.cluster.local"
#   kubectl -n ${GREEN_NAMESPACE} create secret tls backend-tls-cert \
#     --cert=/tmp/btls.crt --key=/tmp/btls.key
apiVersion: v1
kind: ConfigMap
metadata:
  name: backend-tls-conf
  namespace: ${GREEN_NAMESPACE}
data:
  default.conf: |
    server {
      listen 8443 ssl;
      ssl_certificate     /etc/nginx/certs/tls.crt;
      ssl_certificate_key /etc/nginx/certs/tls.key;
      location / { return 200 "backend-tls-ok\n"; }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend-tls
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend-tls
  template:
    metadata:
      labels:
        app: backend-tls
        stack: green
    spec:
      containers:
        - name: nginx
          image: ${NGINX_IMAGE}
          ports:
            - containerPort: 8443
          # TLS 포트이므로 scheme: HTTPS 가 필요합니다. 기본값 HTTP 로 두면
          # 평문 요청이 나가 nginx 가 400 을 반환하고 Pod 가 Ready 되지 않습니다.
          readinessProbe:
            httpGet:
              path: /
              port: 8443
              scheme: HTTPS
            initialDelaySeconds: 3
          volumeMounts:
            - { name: conf,  mountPath: /etc/nginx/conf.d }
            - { name: certs, mountPath: /etc/nginx/certs }
      volumes:
        - name: conf
          configMap: { name: backend-tls-conf }
        - name: certs
          secret: { secretName: backend-tls-cert }
---
apiVersion: v1
kind: Service
metadata:
  name: backend-tls
  namespace: ${GREEN_NAMESPACE}
spec:
  selector:
    app: backend-tls
  ports:
    - port: 8443
      targetPort: 8443
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: backend-tls
  namespace: ${GREEN_NAMESPACE}
spec:
  # 암호화가 목적이므로 https 리스너에만 붙입니다(평문 http 리스너 미사용).
  parentRefs:
    - name: ${SERVICE_NETWORK_NAME}
      namespace: ${LATTICE_SYSTEM_NAMESPACE}
      sectionName: https
  rules:
    - matches:
        - path: { type: PathPrefix, value: / }
      backendRefs:
        - name: backend-tls
          kind: Service
          port: 8443
          weight: 100
---
apiVersion: application-networking.k8s.aws/v1alpha1
kind: TargetGroupPolicy
metadata:
  name: backend-tls
  namespace: ${GREEN_NAMESPACE}
spec:
  targetRef:
    group: ""
    kind: Service
    name: backend-tls
  protocol: HTTPS          # Lattice → Pod 구간 TLS
  protocolVersion: HTTP1
  healthCheck:
    enabled: true
    protocol: HTTPS        # ★ 누락하면 HTTP 로 나가 영구 UNHEALTHY
    path: /
    port: 8443
    statusMatch: "200"
    healthyThresholdCount: 2
    unhealthyThresholdCount: 3
    intervalSeconds: 5
    timeoutSeconds: 2
---
# 검증용 클라이언트 — 재암호화 경로를 호출해 확인합니다.
# GREEN_BACKEND_TLS_ENDPOINT 는 위 HTTPRoute 가 생성된 뒤에 확정되므로
# 07 을 적용한 다음 재렌더링하고 이 Deployment 만 다시 적용하면 됩니다.
#   kubectl apply -f rendered/bluegreen/07-backend-tls.yaml
#   bash scripts/render.sh && kubectl apply -f rendered/bluegreen/07-backend-tls.yaml
#
# 검증:
#   kubectl -n ${GREEN_NAMESPACE} exec deploy/backend-tls-client -c app -- \
#     curl -s -w ' %{http_code}\n' $BACKEND_TLS_URL/        # → backend-tls-ok 200
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend-tls-client
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: backend-tls-client
  template:
    metadata:
      labels:
        app: backend-tls-client
        stack: green
    spec:
      serviceAccountName: frontend        # IAMAuthPolicy 의 Principal 과 동일 신원
      containers:
        - name: app
          image: ${CLIENT_IMAGE}
          command: ["sleep", "infinity"]
          env:
            - name: BACKEND_TLS_URL
              value: http://localhost:8080
        - name: sigv4-proxy
          image: ${SIGV4_PROXY_IMAGE}
          args:
            - --name
            - vpc-lattice-svcs
            - --region
            - ${AWS_REGION}
            - --host
            - ${GREEN_BACKEND_TLS_ENDPOINT}
            - --unsigned-payload
            - --upstream-url-scheme
            - ${SIGV4_UPSTREAM_SCHEME}
            - --log-failed-requests
          ports:
            - containerPort: 8080

---
# IAMAuthPolicy 는 targetRef 가 HTTPRoute 하나만 가리킬 수 있어 라우트마다 필요합니다.
# 05-iamauthpolicy.yaml(HTTPRoute backend)와 정책 본문이 같지만 대상이 다르므로
# 중복 리소스가 아니라 필수 구성입니다. 정책 본문을 공유하려면 Kustomize 등으로
# 템플릿 계층에서 묶어야 합니다(본 리포지토리는 파일 1:1 대응을 우선했습니다).
apiVersion: application-networking.k8s.aws/v1alpha1
kind: IAMAuthPolicy
metadata:
  name: backend-tls-auth
  namespace: ${GREEN_NAMESPACE}
spec:
  targetRef:
    group: gateway.networking.k8s.io
    kind: HTTPRoute
    name: backend-tls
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
