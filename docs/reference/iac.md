# Infrastructure as Code / IaC 구현 상세

[![English](https://img.shields.io/badge/Language-English-blue)](#english)
[![한국어](https://img.shields.io/badge/Language-한국어-red)](#korean)

<a id="english"></a>
## English

### 1. Overview
Declarative environment definition: an eksctl ClusterConfig template plus the `.env` →
envsubst rendering pipeline that injects all environment-dependent values (account, VPC,
subnets, KMS, role ARNs) into every manifest.

### 2. Components
| Component | Path | Purpose |
|---|---|---|
| Cluster definition | `cluster.yaml.tpl` | eksctl ClusterConfig — EKS 1.33, private subnets, KMS secrets encryption, addons |
| Env schema | `.env.example` | All ~50 environment keys with usage comments (committed) |
| Env loader | `scripts/env.sh` | Loading, format validation, REQUIRED_VARS check, resolve_* helpers; `ENV_FILE=.env.stage` switches environments |
| Renderer | `scripts/render.sh` | `*.yaml.tpl` → `rendered/` with envsubst allowlist, placeholder sentinels, unsubstituted-var guard |
| Orchestration | `scripts/migrate.sh`, `scripts/rollback.sh` | Plan/apply lifecycle over the rendered manifests |
| Observability | `scripts/migration-dashboard.sh`, `scripts/measure-cutover.sh` | Read-only state view and zero-downtime measurement |

### 3. Key Decisions
- envsubst allowlist (SUBST_VARS from .env keys only) — prevents corrupting `$` tokens in manifests
- Deferred values (IRSA ARN, Lattice domains) auto-resolved from the cluster; `*_NOT_RESOLVED_YET`
  sentinel when absent (normal state, guarded at apply time)
- `rendered/` is disposable and gitignored — always regenerable

### 4. Code Pointers
- `scripts/env.sh` — REQUIRED_VARS list and resolve_* helpers (single source of truth)
- `scripts/render.sh` — 3-stage fallback (.env → kubectl lookup → sentinel) and guards
- `cluster.yaml.tpl` — nodegroup/addon/IRSA definitions

### 5. Cross-references
- Related modules: `scripts/CLAUDE.md`
- Related ADRs: —
- Related runbooks: `docs/runbooks/bluegreen-cutover.md`

<a id="korean"></a>
## 한국어

### 1. 개요
선언적 환경 정의 계층: eksctl ClusterConfig 템플릿과, 모든 환경 의존값(계정, VPC, 서브넷,
KMS, 역할 ARN)을 매니페스트에 주입하는 `.env` → envsubst 렌더링 파이프라인입니다.

### 2. 구성요소
| 구성요소 | 경로 | 목적 |
|---|---|---|
| 클러스터 정의 | `cluster.yaml.tpl` | eksctl ClusterConfig — EKS 1.33, 프라이빗 서브넷, KMS secrets 암호화, addons |
| 환경 스키마 | `.env.example` | 약 50개 환경 키와 사용 주석 (커밋 대상) |
| 환경 로더 | `scripts/env.sh` | 로딩, 형식 검증, REQUIRED_VARS 검사, resolve_* 헬퍼; `ENV_FILE=.env.stage` 로 다중 환경 전환 |
| 렌더러 | `scripts/render.sh` | `*.yaml.tpl` → `rendered/`, envsubst allowlist, 플레이스홀더 센티널, 미치환 변수 가드 |
| 오케스트레이션 | `scripts/migrate.sh`, `scripts/rollback.sh` | 렌더된 매니페스트에 대한 plan/apply 라이프사이클 |
| 관측 | `scripts/migration-dashboard.sh`, `scripts/measure-cutover.sh` | 읽기 전용 상태 뷰와 무중단 측정 |

### 3. 주요 결정
- envsubst allowlist (SUBST_VARS 는 .env 키만) — 매니페스트 내 무관한 `$` 토큰 오염 방지
- 지연 확정 값(IRSA ARN, Lattice 도메인)은 클러스터에서 자동 조회; 부재 시 `*_NOT_RESOLVED_YET`
  센티널 (정상 상태 — apply 시점에만 가드)
- `rendered/` 는 일회용·gitignore — 항상 재생성 가능

### 4. 코드 포인터
- `scripts/env.sh` — REQUIRED_VARS 목록과 resolve_* 헬퍼 (단일 진실 원천)
- `scripts/render.sh` — 3단 폴백(.env → kubectl 조회 → 센티널)과 가드
- `cluster.yaml.tpl` — 노드그룹/addon/IRSA 정의

### 5. 상호 참조
- 관련 모듈: `scripts/CLAUDE.md`
- 관련 ADR: —
- 관련 런북: `docs/runbooks/bluegreen-cutover.md`
