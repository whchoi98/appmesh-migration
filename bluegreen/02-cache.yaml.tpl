# green cache — 평문 TCP(redis). Lattice 에 올리지 않고 ClusterIP 로 둡니다.
#
# Phase 5 결론(평문 TCP 는 Lattice 전환 불가)이 blue/green 구조에서는 예외 처리가 아니라
# 기본 설계가 됩니다. green 내부 호출자는 cache.${GREEN_NAMESPACE}.svc 를 그대로 씁니다.
# Cloud Map / App Mesh / Lattice 어디에도 등록되지 않습니다.
#
# 주의 — 상태를 가진 컴포넌트: green 의 redis 는 캐시가 비어 있습니다.
# 전환 직후 cold cache 로 인한 백엔드 부하 급증을 감안하거나,
# 캐시를 외부(ElastiCache 등)로 분리해 blue/green 이 공유하도록 설계하세요.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cache
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: cache
  template:
    metadata:
      labels:
        app: cache
        stack: green
    spec:
      containers:
        - name: redis
          image: ${REDIS_IMAGE}
          ports:
            - containerPort: 6379
---
apiVersion: v1
kind: Service
metadata:
  name: cache
  namespace: ${GREEN_NAMESPACE}
spec:
  selector:
    app: cache
  ports:
    - port: 6379
      targetPort: 6379
