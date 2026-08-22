# green backend — 사이드카 없는 nginx. Lattice Target Group 의 타겟이 됩니다.
# blue 의 backend Deployment 는 건드리지 않습니다.
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend
  namespace: ${GREEN_NAMESPACE}
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend
  template:
    metadata:
      labels:
        app: backend
        stack: green
    spec:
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
  namespace: ${GREEN_NAMESPACE}
spec:
  selector:
    app: backend
  ports:
    - port: 80
      targetPort: 80
