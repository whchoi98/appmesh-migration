# HTTP 백엔드: nginx + Cloud Map 서비스 디스커버리
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend
  template:
    metadata:
      labels:
        app: backend
    spec:
      serviceAccountName: backend       # IRSA: Envoy의 App Mesh 접근 권한
      containers:
        - name: nginx
          image: ${NGINX_IMAGE}
          ports:
            - containerPort: 80
          readinessProbe:
            httpGet: { path: /, port: 80 }
---
apiVersion: v1
kind: Service
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  selector:
    app: backend
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualNode
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  podSelector:
    matchLabels:
      app: backend
  listeners:
    - portMapping: { port: 80, protocol: http }
      healthCheck:
        protocol: http
        path: /
        port: 80
        healthyThreshold: 2
        unhealthyThreshold: 3
        intervalMillis: 5000
        timeoutMillis: 2000
  serviceDiscovery:
    awsCloudMap:                    # Cloud Map 기반 디스커버리
      namespaceName: ${CLOUDMAP_NAMESPACE}
      serviceName: backend
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualRouter
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  listeners:
    - portMapping: { port: 80, protocol: http }
  routes:
    - name: to-backend
      httpRoute:
        match: { prefix: / }
        action:
          weightedTargets:
            - virtualNodeRef: { name: backend }
              weight: 100
---
apiVersion: appmesh.k8s.aws/v1beta2
kind: VirtualService
metadata:
  name: backend
  namespace: ${APP_NAMESPACE}
spec:
  awsName: backend.${CLOUDMAP_NAMESPACE}
  provider:
    virtualRouter:
      virtualRouterRef: { name: backend }
