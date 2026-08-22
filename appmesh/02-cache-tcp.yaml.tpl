# TCP 백엔드: redis — App Mesh TCP 리스너 + Cloud Map
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cache
  namespace: ${APP_NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: cache
  template:
    metadata:
      labels:
        app: cache
    spec:
      serviceAccountName: cache        # IRSA: Envoy의 App Mesh 접근 권한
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
  namespace: ${APP_NAMESPACE}
spec:
  selector:
    app: cache
  ports:
    - port: 6379
      targetPort: 6379
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualNode
metadata:
  name: cache
  namespace: ${APP_NAMESPACE}
spec:
  podSelector:
    matchLabels:
      app: cache
  listeners:
    - portMapping: { port: 6379, protocol: tcp }   # TCP 서비스
  serviceDiscovery:
    awsCloudMap:
      namespaceName: ${CLOUDMAP_NAMESPACE}
      serviceName: cache
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualService
metadata:
  name: cache
  namespace: ${APP_NAMESPACE}
spec:
  awsName: cache.${CLOUDMAP_NAMESPACE}
  provider:
    virtualNode:
      virtualNodeRef: { name: cache }
