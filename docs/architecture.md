# Architecture

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

## System Overview

Appmesh-migration is a lab environment that migrates a 3-tier demo app (frontend → backend/cache)
from AWS App Mesh (Envoy sidecar + Cloud Map, EOL 2026-09-30) to Amazon VPC Lattice
(Gateway API Controller + SigV4/IAMAuthPolicy) on a live EKS 1.33 cluster.
The recommended path is blue/green: the green stack is built next to blue in a separate
namespace, and only the entry point (edge) switches traffic — blue is never modified,
so there is no DNS-stale window.

## Components

### Entry Layer
- **bluegreen/06-edge.yaml.tpl** — nginx reverse proxy simulating ALB/Route 53. Switches upstream
  between blue (Cloud Map DNS, http) and green (Lattice domain, https + SNI/Host rewrite).
- **bluegreen/switch-edge.sh** — graceful blue ↔ green switch (conf swap + nginx reload on all running pods).

### Blue Stack (AS-IS · App Mesh, namespace `demo`)
- **appmesh/00-mesh.yaml.tpl** — Mesh + namespace label for Envoy sidecar auto-injection.
- **appmesh/01-backend-http.yaml.tpl / 02-cache-tcp.yaml.tpl / 03-frontend.yaml.tpl** —
  VirtualNode/VirtualRouter/VirtualService + Cloud Map registration (`appmesh-test.local`).

### Green Stack (TO-BE · VPC Lattice, namespace `demo-green`)
- **bluegreen/00–03** — sidecar-free backend/cache + HTTPRoute (http+https listeners) + TargetGroupPolicy.
- **bluegreen/04-frontend.yaml.tpl** — frontend with aws-sigv4-proxy sidecar (`--host` = Lattice domain,
  `--upstream-url-scheme https`).
- **bluegreen/05-iamauthpolicy.yaml.tpl / 07-backend-tls.yaml.tpl** — IAM authorization (mTLS replacement)
  and Lattice→Pod re-encryption (end-to-end TLS).
- **sigv4-inject/** — optional admission-controller-based sigv4-proxy auto-injection (port :8005).

### Gateway Layer
- **lattice/00-gatewayclass.yaml.tpl / 01-gateway.yaml.tpl** — single Gateway definition
  (= Lattice Service Network) with listeners `http:80` / `https:443` (Terminate, managed cert,
  no ACM needed) / `tls:8443` (Passthrough).
- **lattice/install-controller.sh** — Gateway API CRD (experimental) + controller + Lattice prefix-list SG rules.

### Security Layer
- **IRSA** (per-pod IAM roles) — pod identity for Envoy XDS (blue) and SigV4 signing (green).
- **IAMAuthPolicy** — service-level authorization: unsigned 403 / caller identity 200 / other identity 403.
- **scripts/grant-lattice-invoke.sh** — `vpc-lattice-svcs:Invoke` grant (dry-run by default).

### Tooling Layer
- **scripts/env.sh** — `.env` loading, validation, `resolve_*` helpers (single source of truth).
- **scripts/render.sh** — `*.yaml.tpl` → `rendered/` with envsubst allowlist and placeholder sentinels.
- **scripts/migrate.sh / rollback.sh / migration-dashboard.sh / measure-cutover.sh** — orchestration, full teardown, live TUI, zero-downtime measurement.

## Full Architecture Diagram

```mermaid
flowchart TB
  subgraph entry[Entry Layer]
    CLIENT([client]) --> EDGE[edge nginx<br/>bg-edge ns]
  end
  subgraph blue[Blue - App Mesh demo ns]
    BFE[frontend + envoy] --> BBE[backend + envoy]
    BFE --> BCACHE[(cache redis + envoy)]
    CM[(Cloud Map<br/>appmesh-test.local)]
  end
  subgraph gateway[Gateway Layer]
    GW[Gateway = Lattice Service Network<br/>http:80 / https:443 / tls:8443]
    LSVC[Lattice Service<br/>backend / backend-tls]
  end
  subgraph green[Green - VPC Lattice demo-green ns]
    GFE[frontend + sigv4-proxy] 
    GBE[backend]
    GTLS[backend-tls nginx 8443]
    GCACHE[(cache redis ClusterIP)]
    IAP[IAMAuthPolicy]
  end
  EDGE -- "blue: http + Cloud Map DNS" --> BBE
  EDGE -- "green: https + Host/SNI" --> GW
  BFE -.DNS.-> CM
  GFE -- "SigV4 https:443" --> GW
  GW --> LSVC --> GBE
  LSVC --> GTLS
  IAP -. "authorize (unsigned 403)" .-> LSVC
  GFE --> GCACHE
```

## Data Flow Summary

```mermaid
flowchart LR
  Client --> Edge[edge nginx] --> Lattice[Lattice https:443] --> TG[Target Group] --> Backend[green backend]
  GFE[green frontend] --> Sigv4[sigv4-proxy] --> Lattice
  Auth[IAMAuthPolicy] -.-> Lattice
```

## Infrastructure

### Deployment Region
- ap-northeast-2 (Seoul)

### Modules / Resources
| Module | Resources | Description |
|--------|-----------|-------------|
| cluster.yaml.tpl (eksctl) | EKS 1.33, managed nodegroup, KMS secrets encryption, addons | Private-subnet cluster in existing VPC |
| lattice/install-controller.sh | Gateway API CRDs, controller IRSA, SG prefix-list rules | Creates/attaches Lattice Service Network |
| appmesh/install-controller.sh | App Mesh controller, Cloud Map private DNS namespace | AS-IS stack (to be removed in Phase 6) |
| sigv4-inject/install-controller.sh | sigv4-proxy admission controller + patched webhook | Optional sidecar auto-injection (Appendix D) |

## Key Design Decisions

- **Blue/green over in-place** — in-place cutover leaves a 4.5–5 min DNS blackhole (Cloud Map TTL 300s,
  measured); blue/green measured 0 failures (269 + 300 + 300 requests). See ADR-001.
- **Keep cache on ClusterIP** — plaintext TCP cannot move to Lattice (SNI-based TLS passthrough only,
  no TCP health checks, no IAMAuthPolicy on passthrough). See ADR-002.
- **SigV4 + IAMAuthPolicy replaces mTLS** — pod IAM role becomes the identity (was: cert SAN);
  removes SPIRE/private-CA operational burden while keeping per-service authorization.
- **HTTPS listener without ACM** — Lattice auto-issues a managed cert for its generated FQDN;
  `certificateRefs: name: unused` satisfies the Gateway API CEL rule only.

## Operations
- Detailed migration procedure: see [docs/migration-procedure.md](migration-procedure.md)
- Cutover/Rollback: see [docs/runbooks/bluegreen-cutover.md](runbooks/bluegreen-cutover.md)
- Full procedure runbook: see [README.md](../README.md), measured results: [MIGRATION-GUIDE.md](../MIGRATION-GUIDE.md)

---

<a id="korean"></a>

# 한국어

## 시스템 개요

Appmesh-migration 은 3-tier 데모 앱(frontend → backend/cache)을 AWS App Mesh(Envoy 사이드카 +
Cloud Map, EOL 2026-09-30)에서 Amazon VPC Lattice(Gateway API Controller + SigV4/IAMAuthPolicy)로
실제 EKS 1.33 클러스터에서 이전하는 랩 환경입니다. 권장 경로는 blue/green 으로, 별도
네임스페이스에 green 스택을 병행 구축하고 진입점(edge)만 전환합니다 — blue 를 건드리지 않아
DNS stale 구간이 없습니다.

## 구성요소

### 진입 계층
- **bluegreen/06-edge.yaml.tpl** — ALB/Route 53 을 시뮬레이션하는 nginx 리버스 프록시.
  blue(Cloud Map DNS, http)와 green(Lattice 도메인, https + SNI/Host 재작성) 사이를 전환합니다.
- **bluegreen/switch-edge.sh** — graceful blue ↔ green 전환 (실행 중인 모든 pod 의 conf 교체 + reload).

### Blue 스택 (AS-IS · App Mesh, `demo` 네임스페이스)
- **appmesh/00-mesh.yaml.tpl** — Mesh + Envoy 사이드카 자동 주입용 네임스페이스 라벨.
- **appmesh/01~03** — VirtualNode/VirtualRouter/VirtualService + Cloud Map 등록(`appmesh-test.local`).

### Green 스택 (TO-BE · VPC Lattice, `demo-green` 네임스페이스)
- **bluegreen/00~03** — 사이드카 없는 backend/cache + HTTPRoute(http+https 리스너) + TargetGroupPolicy.
- **bluegreen/04-frontend.yaml.tpl** — aws-sigv4-proxy 사이드카를 단 frontend (`--host` = Lattice 도메인,
  `--upstream-url-scheme https`).
- **bluegreen/05-iamauthpolicy.yaml.tpl / 07-backend-tls.yaml.tpl** — IAM 인가(mTLS 대체)와
  Lattice→Pod 재암호화(end-to-end TLS).
- **sigv4-inject/** — admission controller 기반 sigv4-proxy 자동 주입 (선택, 포트 :8005).

### Gateway 계층
- **lattice/00-gatewayclass.yaml.tpl / 01-gateway.yaml.tpl** — Gateway 단일 정의(= Lattice Service
  Network), 리스너 `http:80` / `https:443`(Terminate, 관리형 인증서 — ACM 불필요) / `tls:8443`(Passthrough).
- **lattice/install-controller.sh** — Gateway API CRD(experimental) + 컨트롤러 + Lattice prefix list SG 허용.

### 보안 계층
- **IRSA** (Pod 별 IAM Role) — Envoy XDS(blue)와 SigV4 서명(green)의 Pod 신원.
- **IAMAuthPolicy** — 서비스 단위 인가: 무서명 403 / 호출자 신원 200 / 타 신원 403.
- **scripts/grant-lattice-invoke.sh** — `vpc-lattice-svcs:Invoke` 권한 부여 (기본 dry-run).

### 도구 계층
- **scripts/env.sh** — `.env` 로딩·검증, `resolve_*` 헬퍼 (단일 진실 원천).
- **scripts/render.sh** — `*.yaml.tpl` → `rendered/`, envsubst allowlist 와 플레이스홀더 센티널.
- **scripts/migrate.sh / rollback.sh / migration-dashboard.sh / measure-cutover.sh** — 오케스트레이션, 전체 원복, 실시간 TUI, 무중단 측정.

## 전체 아키텍처 다이어그램

```mermaid
flowchart TB
  subgraph entry[Entry Layer]
    CLIENT([client]) --> EDGE[edge nginx<br/>bg-edge ns]
  end
  subgraph blue[Blue - App Mesh demo ns]
    BFE[frontend + envoy] --> BBE[backend + envoy]
    BFE --> BCACHE[(cache redis + envoy)]
    CM[(Cloud Map<br/>appmesh-test.local)]
  end
  subgraph gateway[Gateway Layer]
    GW[Gateway = Lattice Service Network<br/>http:80 / https:443 / tls:8443]
    LSVC[Lattice Service<br/>backend / backend-tls]
  end
  subgraph green[Green - VPC Lattice demo-green ns]
    GFE[frontend + sigv4-proxy] 
    GBE[backend]
    GTLS[backend-tls nginx 8443]
    GCACHE[(cache redis ClusterIP)]
    IAP[IAMAuthPolicy]
  end
  EDGE -- "blue: http + Cloud Map DNS" --> BBE
  EDGE -- "green: https + Host/SNI" --> GW
  BFE -.DNS.-> CM
  GFE -- "SigV4 https:443" --> GW
  GW --> LSVC --> GBE
  LSVC --> GTLS
  IAP -. "authorize (unsigned 403)" .-> LSVC
  GFE --> GCACHE
```

## 데이터 흐름 요약

```mermaid
flowchart LR
  Client --> Edge[edge nginx] --> Lattice[Lattice https:443] --> TG[Target Group] --> Backend[green backend]
  GFE[green frontend] --> Sigv4[sigv4-proxy] --> Lattice
  Auth[IAMAuthPolicy] -.-> Lattice
```

## 인프라

### 배포 리전
- ap-northeast-2 (서울)

### 모듈 / 리소스
| 모듈 | 리소스 | 설명 |
|--------|-----------|-------------|
| cluster.yaml.tpl (eksctl) | EKS 1.33, managed nodegroup, KMS secrets 암호화, addons | 기존 VPC 프라이빗 서브넷 클러스터 |
| lattice/install-controller.sh | Gateway API CRD, 컨트롤러 IRSA, SG prefix list 허용 | Lattice Service Network 생성·연결 |
| appmesh/install-controller.sh | App Mesh 컨트롤러, Cloud Map 프라이빗 DNS 네임스페이스 | AS-IS 스택 (Phase 6 에서 제거 예정) |
| sigv4-inject/install-controller.sh | sigv4-proxy admission controller + 패치된 웹훅 | 선택적 사이드카 자동 주입 (부록 D) |

## 핵심 설계 결정

- **in-place 대신 blue/green** — in-place 전환은 DNS 블랙홀 4.5~5분(Cloud Map TTL 300s, 실측);
  blue/green 은 실패 0건 실측(269 + 300 + 300 요청). ADR-001 참조.
- **cache 는 ClusterIP 유지** — 평문 TCP 는 Lattice 전환 불가(SNI 기반 TLS passthrough 만 지원,
  TCP 헬스체크 미지원, passthrough 에 IAMAuthPolicy 불가). ADR-002 참조.
- **mTLS 를 SigV4 + IAMAuthPolicy 로 대체** — 신원이 인증서 SAN 에서 Pod IAM Role 로 전환;
  SPIRE/사설 CA 운영 부담 제거, 서비스 단위 인가는 유지.
- **ACM 없는 HTTPS 리스너** — Lattice 가 자기 생성 FQDN 에 관리형 인증서를 자동 발급;
  `certificateRefs: name: unused` 는 Gateway API CEL 규칙 충족용.

## 운영
- 마이그레이션 상세 절차서: [docs/migration-procedure.md](migration-procedure.md)
- 전환/롤백: [docs/runbooks/bluegreen-cutover.md](runbooks/bluegreen-cutover.md)
- 전체 절차 런북: [README.md](../README.md), 실측 결과: [MIGRATION-GUIDE.md](../MIGRATION-GUIDE.md)
