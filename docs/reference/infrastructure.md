# Infrastructure / 인프라 구현 상세

[![English](https://img.shields.io/badge/Language-English-blue)](#english)
[![한국어](https://img.shields.io/badge/Language-한국어-red)](#korean)

<a id="english"></a>
## English

### 1. Overview
Kubernetes manifests (as `*.yaml.tpl` templates) that define the blue (App Mesh) and green
(VPC Lattice) stacks, the entry-point harness, and the controllers that operate them on EKS.

### 2. Components
| Component | Path | Purpose |
|---|---|---|
| App Mesh stack (AS-IS) | `appmesh/*.yaml.tpl` | Mesh/VirtualNode/VirtualService + Cloud Map, Envoy sidecar injection |
| Lattice stack (TO-BE) | `lattice/*.yaml.tpl` | GatewayClass/Gateway/HTTPRoute/TLSRoute/IAMAuthPolicy/TargetGroupPolicy |
| Blue/green stack | `bluegreen/*.yaml.tpl` | demo-green namespace stack, edge harness, backend-tls re-encryption |
| Sidecar auto-injection | `sigv4-inject/` | aws-sigv4-proxy admission controller (optional, port :8005) |
| Controllers | `appmesh/install-controller.sh`, `lattice/install-controller.sh` | Helm installs + SG prefix-list rules |

### 3. Key Decisions
- Blue/green over in-place — [ADR-001](../decisions/ADR-001-bluegreen-over-inplace.md)
- Plaintext TCP cache stays ClusterIP — [ADR-002](../decisions/ADR-002-cache-stays-clusterip.md)
- Single Gateway definition (`lattice/01-gateway.yaml.tpl`) — routes attach via parentRefs only
- HTTPS listener without ACM (Lattice managed cert; dummy certificateRefs)

### 4. Code Pointers
- `lattice/01-gateway.yaml.tpl` — the only Gateway definition (3 listeners: 80/443/8443)
- `bluegreen/06-edge.yaml.tpl` — entry-point harness with 4 measured pitfalls in header comments
- `lattice/install-controller.sh` — Gateway API CRD (experimental) + Lattice prefix-list SG rules
- `bluegreen/07-backend-tls.yaml.tpl` — Lattice→Pod re-encryption (healthCheck.protocol: HTTPS required)

### 5. Cross-references
- Related modules: `appmesh/CLAUDE.md`, `lattice/CLAUDE.md`, `bluegreen/CLAUDE.md`
- Related ADRs: ADR-001, ADR-002
- Related runbooks: `docs/runbooks/bluegreen-cutover.md`

<a id="korean"></a>
## 한국어

### 1. 개요
blue(App Mesh)·green(VPC Lattice) 스택, 진입점 하네스, 이를 구동하는 컨트롤러를 EKS 위에
정의하는 Kubernetes 매니페스트(`*.yaml.tpl` 템플릿) 계층입니다.

### 2. 구성요소
| 구성요소 | 경로 | 목적 |
|---|---|---|
| App Mesh 스택 (AS-IS) | `appmesh/*.yaml.tpl` | Mesh/VirtualNode/VirtualService + Cloud Map, Envoy 사이드카 주입 |
| Lattice 스택 (TO-BE) | `lattice/*.yaml.tpl` | GatewayClass/Gateway/HTTPRoute/TLSRoute/IAMAuthPolicy/TargetGroupPolicy |
| blue/green 스택 | `bluegreen/*.yaml.tpl` | demo-green 스택, edge 하네스, backend-tls 재암호화 |
| 사이드카 자동 주입 | `sigv4-inject/` | aws-sigv4-proxy admission controller (선택, 포트 :8005) |
| 컨트롤러 | `appmesh/install-controller.sh`, `lattice/install-controller.sh` | Helm 설치 + SG prefix list 허용 |

### 3. 주요 결정
- in-place 대신 blue/green — [ADR-001](../decisions/ADR-001-bluegreen-over-inplace.md)
- 평문 TCP cache 는 ClusterIP 유지 — [ADR-002](../decisions/ADR-002-cache-stays-clusterip.md)
- Gateway 단일 정의 (`lattice/01-gateway.yaml.tpl`) — 라우트는 parentRefs 로만 참조
- ACM 없는 HTTPS 리스너 (Lattice 관리형 인증서; 더미 certificateRefs)

### 4. 코드 포인터
- `lattice/01-gateway.yaml.tpl` — 유일한 Gateway 정의 (리스너 3개: 80/443/8443)
- `bluegreen/06-edge.yaml.tpl` — 실측 함정 4개가 헤더 주석에 기록된 진입점 하네스
- `lattice/install-controller.sh` — Gateway API CRD(experimental) + Lattice prefix list SG 허용
- `bluegreen/07-backend-tls.yaml.tpl` — Lattice→Pod 재암호화 (healthCheck.protocol: HTTPS 필수)

### 5. 상호 참조
- 관련 모듈: `appmesh/CLAUDE.md`, `lattice/CLAUDE.md`, `bluegreen/CLAUDE.md`
- 관련 ADR: ADR-001, ADR-002
- 관련 런북: `docs/runbooks/bluegreen-cutover.md`
