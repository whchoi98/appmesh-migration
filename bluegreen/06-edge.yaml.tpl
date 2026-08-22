# 진입점(ingress) 시뮬레이터 — blue/green 전환 스위치를 관측 가능하게 만드는 테스트 하네스
#
# 실제 환경에서 이 역할은 ALB/NLB 타깃그룹 또는 Route 53 레코드가 담당합니다.
# 여기서는 nginx 리버스 프록시의 upstream 을 blue ↔ green 으로 바꾸고
# graceful reload 하는 방식으로 같은 성질(양쪽이 동시에 살아있는 무중단 전환)을 재현합니다.
#
#   blue  : http  → backend.${CLOUDMAP_NAMESPACE}            (App Mesh / Cloud Map 경로)
#   green : https → ${GREEN_BACKEND_ENDPOINT}:${LATTICE_HTTPS_PORT}  (Lattice https 리스너)
#
# 전환:  bash bluegreen/switch-edge.sh green | blue
#
# ── 설계상 반드시 지켜야 하는 것 4가지 (모두 실측으로 확인한 함정) ──────────────
# 1. green 은 **https 리스너**로 보냅니다. http 리스너로 보내면 라우트에서 http
#    parentRef 를 제거하는 순간 Lattice 80 리스너가 사라져 엣지가 000 으로 단절됩니다.
# 2. `proxy_http_version 1.1` 필수. nginx 기본값(1.0)으로 App Mesh Envoy 에 보내면
#    Envoy 가 426 Upgrade Required 를 반환합니다.
# 3. `resolver ... ipv6=off` 필수. Lattice 도메인은 A(169.254.171.0)와
#    AAAA(fd00:ec2:80::a9fe:ab00)를 모두 반환하는데 클러스터가 IPv4 전용이라
#    IPv6 를 고르면 `connect() failed (101: Network is unreachable)` 가 납니다.
#    변수 기반 proxy_pass 로 런타임에 재해석하므로 blue 의 Cloud Map IP 변경도 따라갑니다.
# 4. readinessProbe 는 **로컬 /healthz** 를 봅니다. upstream 을 보게 하면 green 에
#    IAMAuthPolicy 를 켠 순간 403 → NotReady → 엔드포인트 제거로 이어져
#    전송 경로 문제와 인증 문제를 구분할 수 없습니다.
#
# ⚠ 이 하네스는 SigV4 서명을 하지 않습니다. green 에 IAMAuthPolicy 를 적용하면 403 입니다.
#   전환 무중단 측정은 인증 적용 **전에** 수행하세요(부록 C-3 측정이 그 순서입니다).
#   인증 적용 후에도 하네스를 쓰려면 엣지에 서명 사이드카를 붙여야 합니다.
apiVersion: v1
kind: Namespace
metadata:
  name: bg-edge
  labels:
    role: entrypoint-harness
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: edge-seed
  namespace: bg-edge
data:
  # 초기 상태 = blue
  default.conf: |
    server {
      listen 80;
      resolver ${CLUSTER_DNS_IP} ipv6=off valid=10s;
      location = /healthz { return 200 "edge-ok\n"; }
      location / {
        set $upstream "backend.${CLOUDMAP_NAMESPACE}";
        proxy_pass http://$upstream$request_uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
      }
    }
  blue.conf: |
    server {
      listen 80;
      resolver ${CLUSTER_DNS_IP} ipv6=off valid=10s;
      location = /healthz { return 200 "edge-ok\n"; }
      location / {
        set $upstream "backend.${CLOUDMAP_NAMESPACE}";
        proxy_pass http://$upstream$request_uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
      }
    }
  green.conf: |
    server {
      listen 80;
      resolver ${CLUSTER_DNS_IP} ipv6=off valid=10s;
      location = /healthz { return 200 "edge-ok\n"; }
      location / {
        set $upstream "${GREEN_BACKEND_ENDPOINT}";
        proxy_pass https://$upstream:${LATTICE_HTTPS_PORT}$request_uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        # Lattice 는 Host/SNI 로 서비스를 식별합니다. 둘 다 Lattice 도메인이어야 합니다.
        proxy_set_header Host ${GREEN_BACKEND_ENDPOINT};
        proxy_ssl_server_name on;
        proxy_ssl_name ${GREEN_BACKEND_ENDPOINT};
      }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: edge
  namespace: bg-edge
spec:
  replicas: 1
  selector:
    matchLabels:
      app: edge
  template:
    metadata:
      labels:
        app: edge
    spec:
      containers:
        - name: nginx
          image: ${NGINX_IMAGE}
          # ConfigMap 은 읽기 전용이므로 emptyDir 로 복사해 두고, 전환 시 이 파일만 교체합니다.
          command:
            - /bin/sh
            - -c
            - cp /seed/default.conf /etc/nginx/conf.d/default.conf && exec nginx -g 'daemon off;'
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet: { path: /healthz, port: 80 }   # upstream 상태와 분리
            initialDelaySeconds: 3
          volumeMounts:
            - { name: seed, mountPath: /seed }
            - { name: conf, mountPath: /etc/nginx/conf.d }
      volumes:
        - name: seed
          configMap: { name: edge-seed }
        - name: conf
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: edge
  namespace: bg-edge
spec:
  selector:
    app: edge
  ports:
    - port: 80
      targetPort: 80
