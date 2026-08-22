# green 네임스페이스 — App Mesh 미참여
#
# blue(${APP_NAMESPACE}) 는 Mesh 의 namespaceSelector 라벨 'mesh: ${MESH_NAME}' 를 갖지만
# 여기에는 붙이지 않습니다. 따라서
#   - Envoy 사이드카가 주입되지 않습니다
#   - VirtualNode/Cloud Map 등록이 발생하지 않습니다
#   - blue 의 Cloud Map A 레코드에 어떤 변화도 주지 않습니다  ← 전환 중 실패 0 의 근거
apiVersion: v1
kind: Namespace
metadata:
  name: ${GREEN_NAMESPACE}
  labels:
    stack: green
    migration: appmesh-to-lattice
