# 프론트엔드(호출자): curl 가능한 범용 이미지 — backend(HTTP), cache(TCP) 호출 검증용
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
      serviceAccountName: frontend    # IRSA: Envoy의 App Mesh 접근 권한
      containers:
        - name: app
          image: ${CLIENT_IMAGE}
          command: ["sleep", "infinity"]   # 테스트 호출용 (kubectl exec)
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
  namespace: ${APP_NAMESPACE}
spec:
  selector:
    app: frontend
  ports:
    - port: 80
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualNode
metadata:
  name: frontend
  namespace: ${APP_NAMESPACE}
spec:
  podSelector:
    matchLabels:
      app: frontend
  listeners:
    - portMapping: { port: 80, protocol: http }
  backends:                                  # 메시 내 호출 대상 등록
    - virtualService:
        virtualServiceRef: { name: backend }
    - virtualService:
        virtualServiceRef: { name: cache }
  serviceDiscovery:
    awsCloudMap:
      namespaceName: ${CLOUDMAP_NAMESPACE}
      serviceName: frontend
