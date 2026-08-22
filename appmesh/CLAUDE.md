# appmesh Module (AS-IS · blue)

## Role
마이그레이션 원본(source) 상태 — App Mesh(Envoy 사이드카) + Cloud Map 기반 데모 앱.
`demo` 네임스페이스에 배포되며, blue/green 설계상 **폐기(Phase 6) 전까지 수정하지 않는다.**

## Key Files
- `00-mesh.yaml.tpl` — Mesh(namespaceSelector) + demo 네임스페이스 (sidecar 주입 라벨)
- `01-backend-http.yaml.tpl` — backend(HTTP:80) VirtualNode/VirtualRouter/VirtualService + Cloud Map
- `02-cache-tcp.yaml.tpl` — cache(TCP:6379) VirtualNode/VirtualService (Router 없음 — 직접 참조)
- `03-frontend.yaml.tpl` — 호출자 frontend (backends 에 두 VirtualService 등록)
- `install-controller.sh` — App Mesh 컨트롤러 + Cloud Map 네임스페이스 (전파 1~2분 대기 필요)
- `create-irsa.sh` — Pod 별 IRSA (Envoy XDS 필수; 이후 SigV4 신원으로 재사용)

## Rules
- App Mesh EOL(2026-09-30) 이후 upstream(eks-charts) 변경으로 설치 스크립트가 깨질 수 있음 —
  재구축 시 버전 pin 검토
- IRSA 누락 시 Envoy 가 Unauthorized 로 영구 NotReady — create-irsa.sh 를 매니페스트 적용 전에 실행
- Cloud Map DNS TTL 하향(300s→30s)은 in-place 전환 시에만 필요 (ADR-001)
