# Phase 5 대조군 — TLS 를 직접 종료하는 nginx 백엔드
#
# 목적: "TCP 서비스가 안 되는 것"이 TLS passthrough 자체의 한계인지,
#       redis 가 TLS 를 말하지 못하기 때문인지 원인을 분리 검증합니다.
#
# ⚠ 전제 1 — TLSRoute 는 Gateway API experimental 채널 CRD 입니다(05 파일 헤더 참조).
# ⚠ 전제 2 — 아래 Secret 을 먼저 만들어야 Pod 가 기동합니다:
#
#   openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
#     -keyout /tmp/tls.key -out /tmp/tls.crt \
#     -subj "/CN=tlsbackend.${CLOUDMAP_NAMESPACE}" \
#     -addext "subjectAltName=DNS:tlsbackend.${CLOUDMAP_NAMESPACE}"
#   kubectl -n ${APP_NAMESPACE} create secret tls tlsbackend-cert \
#     --cert=/tmp/tls.crt --key=/tmp/tls.key
#
# 검증 방법 (SNI 를 TLSRoute hostname 으로 맞춰야 통과):
#   curl -k --connect-to "tlsbackend.${CLOUDMAP_NAMESPACE}:${LATTICE_TLS_PASSTHROUGH_PORT}:<lattice-dns>:${LATTICE_TLS_PASSTHROUGH_PORT}" \
#     https://tlsbackend.${CLOUDMAP_NAMESPACE}:${LATTICE_TLS_PASSTHROUGH_PORT}/    # -> tls-passthrough-ok / 200
#   curl -k https://<lattice-dns>:${LATTICE_TLS_PASSTHROUGH_PORT}/                 # -> exit 35 (SNI 불일치)
apiVersion: v1
kind: ConfigMap
metadata:
  name: tlsbackend-conf
  namespace: ${APP_NAMESPACE}
data:
  default.conf: |
    server {
      listen 8443 ssl;
      ssl_certificate     /etc/nginx/certs/tls.crt;
      ssl_certificate_key /etc/nginx/certs/tls.key;
      location / { return 200 "tls-passthrough-ok\n"; }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: tlsbackend
  namespace: ${APP_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: tlsbackend
  template:
    metadata:
      labels:
        app: tlsbackend
    spec:
      containers:
        - name: nginx
          image: ${NGINX_IMAGE}
          ports:
            - containerPort: 8443
          volumeMounts:
            - { name: conf,  mountPath: /etc/nginx/conf.d }
            - { name: certs, mountPath: /etc/nginx/certs }
      volumes:
        - name: conf
          configMap: { name: tlsbackend-conf }
        - name: certs
          secret: { secretName: tlsbackend-cert }
---
apiVersion: v1
kind: Service
metadata:
  name: tlsbackend
  namespace: ${APP_NAMESPACE}
spec:
  selector:
    app: tlsbackend
  ports:
    - port: 8443
      targetPort: 8443
---
apiVersion: gateway.networking.k8s.io/v1alpha2
kind: TLSRoute
metadata:
  name: tlsbackend
  namespace: ${APP_NAMESPACE}
spec:
  hostnames:
    - tlsbackend.${CLOUDMAP_NAMESPACE}
  parentRefs:
    - name: ${SERVICE_NETWORK_NAME}
      namespace: ${LATTICE_SYSTEM_NAMESPACE}
      sectionName: tls
  rules:
    - backendRefs:
        - name: tlsbackend
          kind: Service
          port: 8443
