# bluegreen Module (전환 · 권장 경로)

## Role
blue(demo)를 건드리지 않고 green(demo-green) 스택을 병행 구축한 뒤 진입점(edge)만 전환하는
blue/green cutover 구현. 실측: 전환·롤백 실패 0건 — 1차 269요청 + 재검증 300요청 × 2회 (ADR-001).

## Key Files
- `00-namespace.yaml.tpl` — demo-green (**mesh 라벨 없음** → 사이드카 미주입·Cloud Map 미등록)
- `01-backend.yaml.tpl` / `02-cache.yaml.tpl` — 사이드카 없는 backend, ClusterIP redis (ADR-002)
- `03-backend-route.yaml.tpl` — green HTTPRoute (http+https parentRefs) + TargetGroupPolicy
- `04-frontend.yaml.tpl` — sigv4-proxy 사이드카, `--host` 에 Lattice 도메인 고정 (재렌더 의존)
- `05-iamauthpolicy.yaml.tpl` — green 전용 인가. **edge 하네스는 서명이 없어 적용 시 403** (문서화된 제약)
- `06-edge.yaml.tpl` — 진입점 시뮬레이터. 헤더의 실측 함정 4개(https 리스너, HTTP/1.1, ipv6=off, 로컬 healthz) 준수
- `07-backend-tls.yaml.tpl` — Lattice→Pod 재암호화 (`healthCheck.protocol: HTTPS` 필수)
- `switch-edge.sh` — blue ↔ green 전환 (Running·비종료 pod 전체 순회)
- `create-green-irsa.sh` / `create-backend-tls-cert.sh` — green IRSA, 자체 서명 인증서 Secret

## Rules
- **demo(blue)를 절대 수정하지 않는다** — 무중단의 근거가 'blue 무변경'이다
- edge 전환 상태는 pod 의 emptyDir 에만 존재 — pod 재시작 시 blue 로 복귀 (비영속, 하네스 한계)
- 03/04/07 은 Route 생성 → 재렌더링 → 적용 순서 의존 — `scripts/migrate.sh` 가 순서를 보장
- Lattice 는 Host/SNI 로 서비스를 식별 — edge green 경로는 둘 다 Lattice 도메인이어야 함
