# Helm 차트가 GatewayClass를 만들어주지 않으므로 직접 적용해야 합니다.
# 누락 시 Gateway 가 PROGRAMMED 되지 않습니다.
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: ${GATEWAY_CLASS_NAME}
spec:
  controllerName: application-networking.k8s.aws/gateway-api-controller
