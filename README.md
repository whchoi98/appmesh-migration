# App Mesh to VPC Lattice Migration Lab

[![License](https://img.shields.io/badge/License-Not%20Declared-lightgrey.svg)]()
[![Version](https://img.shields.io/badge/Version-0.1.0-green.svg)]()
[![EKS](https://img.shields.io/badge/EKS-1.33-orange.svg)]()
[![Gateway API](https://img.shields.io/badge/Gateway%20API-experimental-blue.svg)]()
<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

Migrate a live EKS workload from AWS App Mesh (EOL 2026-09-30) to Amazon VPC Lattice with a measured zero-failure blue/green cutover — orchestration, rollback, live dashboard, and a cutover measurement harness included. | 실제 EKS 워크로드를 AWS App Mesh(EOL 2026-09-30)에서 Amazon VPC Lattice로 무실패 실측 blue/green 전환으로 이전합니다 — 오케스트레이션, 원복, 실시간 대시보드, 무중단 측정 하네스 포함.

---

<a id="english"></a>

# English

## Overview

This lab migrates a 3-tier demo app (frontend → backend/cache) from AWS App Mesh (Envoy
sidecar + Cloud Map) to Amazon VPC Lattice (Gateway API Controller + SigV4/IAMAuthPolicy)
on a live EKS 1.33 cluster. The recommended path is blue/green: the green stack is built in
a separate namespace next to blue, and only the entry point switches traffic — blue is never
modified, so there is no DNS-stale window. Every step, pitfall, and number in this repository
was verified on a real cluster (two full cycles: rollback → migrate → 300-request
zero-failure measurement → IAM auth → end-to-end TLS).

## Features

- **Zero-failure blue/green cutover** — Build green (`demo-green`) next to blue (`demo`) and
  switch only the edge. Measured: 0 failures across 269 + 300 + 300 requests including
  cutover and rollback windows.
- **Plan/apply orchestration (`scripts/migrate.sh`)** — 10 steps with built-in gates:
  state-detected idempotent resume (done steps are skipped), placeholder guards, Lattice
  provisioning-window polling, upstream-color verification (not just HTTP 200), and automatic
  blue fallback on failure.
- **Full teardown rollback (`scripts/rollback.sh`)** — Fail-closed gates (edge-path live check
  before the irreversible route deletion), bounded finalizer waits, IRSA cleanup.
- **Live TUI dashboard (`scripts/migration-dashboard.sh`)** — Read-only. Traffic-path diagram
  with active color, IAM-auth state, stale `--host` detection after route recreation, and a
  10-item migration checklist inferred from cluster state.
- **Cutover measurement harness (`scripts/measure-cutover.sh`)** — Parameterized request
  count/interval, per-request failure indices, exit 1 on any failure (pipeline gate).
- **mTLS replacement, measured** — Identity moves from certificate SANs to pod IAM roles:
  unsigned 403 / caller identity 200 / other identity 403, plus optional Lattice→Pod
  re-encryption for end-to-end TLS (no ACM required for the Lattice-generated domain).

## Architecture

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

- The edge (nginx harness, standing in for ALB/Route 53) proxies to blue via Cloud Map DNS
  (http) or to green via the Lattice domain (https + Host/SNI rewrite) — switching is a
  graceful nginx reload, lossless while both stacks are alive.
- Identity model: App Mesh mTLS certificate SANs are replaced by pod IAM roles (IRSA); the
  sigv4-proxy sidecar signs requests transparently and IAMAuthPolicy enforces per-service
  authorization (caller permission and service policy apply independently — defense in depth).
- Plaintext TCP (redis) cannot move to Lattice (SNI-based TLS passthrough only, no TCP health
  checks, no IAMAuthPolicy on passthrough) — green keeps cache on ClusterIP (ADR-002).

## Prerequisites

- AWS CLI v2 with credentials for the target account/region (verified on `ap-northeast-2`)
- kubectl (EKS 1.33 compatible), eksctl, helm, envsubst (`yum install gettext`), openssl
- An existing VPC with private subnets (the eksctl template reuses it), or adjust
  `cluster.yaml.tpl`
- Gateway API CRDs must be the **experimental channel** (TLSRoute) — handled by
  `lattice/install-controller.sh`

## Installation

```bash
# Clone the repository
git clone https://github.com/whchoi98/appmesh-migration.git
cd appmesh-migration

# One-command environment check + .env scaffold + git hooks
bash scripts/setup.sh

# Fill in account/region/VPC/subnet/KMS values
$EDITOR .env

# Render all manifests (unresolved-variable guard included)
bash scripts/render.sh
```

Private-subnet accounts with interface VPC endpoints: allow the new cluster security group
on the endpoint SGs (443) right after cluster creation, or node bootstrap fails — see
[docs/migration-procedure.md §2.4](docs/migration-procedure.md).

### Live Verification Record

On 2026-08-24, the full migration cycle was executed twice end-to-end on a live EKS 1.33
cluster in `ap-northeast-2`:

- **Rollback**: full green teardown (policies → routes → namespaces → IRSA) in ~75-90s, with
  the edge-path live check (HTTP 200 via blue) gating the irreversible route deletion.
- **Migration (steps 1-8)**: ~2.5 minutes including IRSA CloudFormation and Lattice domain
  assignment; interrupted runs resume with done steps skipped.
- **Zero-downtime measurement**: 300 requests × 0.2s with two switches (green→blue→green)
  inside the window — **300/300 success, 0 failures** (plus 269/269 in the first campaign).
- **IAM auth**: unsigned direct call 403 / signed 200; enforcement propagates per path —
  the edge path converged to 403 tens of seconds after the direct path (measured, polled).
- **End-to-end TLS**: client → Lattice (managed cert, no ACM) → pod (8443 TLS) returned 200.
- **Provisioning window discovered**: a newly created Lattice service returns connection
  reset/502 (listener not ready) → 404 (Host not yet registered) → 200 within ~1 minute.
  All verification steps poll through this window — a one-shot check right after creation
  is not a valid check.

## Usage

The full step-by-step procedure with gates and troubleshooting lives in
[docs/migration-procedure.md](docs/migration-procedure.md). The short version:

```bash
# Phase 1 — AS-IS (blue): cluster + App Mesh + baseline
eksctl create cluster -f rendered/cluster.yaml
bash appmesh/install-controller.sh && bash appmesh/create-irsa.sh
bash scripts/render.sh && kubectl apply -f rendered/appmesh/

# Phase 2-3 — Lattice + blue/green cutover (steps auto-detected, resumable)
bash lattice/install-controller.sh
bash scripts/migrate.sh                       # plan only — shows done/pending steps
bash scripts/migrate.sh --apply               # steps 1-8: green stack, verify, edge, switch
bash scripts/migration-dashboard.sh --watch   # live traffic-path view (read-only)

# Measure the cutover (run switches in another terminal during the window)
bash scripts/measure-cutover.sh 300 0.2
bash bluegreen/switch-edge.sh blue && sleep 10 && bash bluegreen/switch-edge.sh green

# Phase 4+ — IAM auth (mTLS replacement) and end-to-end TLS
bash scripts/migrate.sh --apply --with-auth
bash scripts/migrate.sh --apply --with-tls

# Rollback at any time
bash bluegreen/switch-edge.sh blue            # instant traffic rollback (lossless)
bash scripts/rollback.sh --apply              # full green teardown (plan shown first)
```

## Configuration

All environment-dependent values live in a single `.env` file (never committed);
`scripts/render.sh` injects them into every manifest. Key variables — see `.env.example`
for the full annotated list (~50 keys):

| Variable | Description | Default |
|----------|-------------|---------|
| `AWS_ACCOUNT_ID` / `AWS_REGION` | Target account and region | (none) |
| `CLUSTER_NAME` | EKS cluster name | `appmesh-lattice-mig` |
| `VPC_ID`, `SUBNET_ID_AZ_A/B` | Existing VPC and private subnets | (none) |
| `SECRETS_KMS_KEY_ARN` | KMS key for EKS secrets encryption (account/region cross-checked) | (none) |
| `APP_NAMESPACE` / `GREEN_NAMESPACE` | Blue / green namespaces | `demo` / `demo-green` |
| `CLOUDMAP_NAMESPACE` | Cloud Map private DNS namespace (blue discovery) | `appmesh-test.local` |
| `SERVICE_NETWORK_NAME` | Gateway name = Lattice Service Network | `appmesh-lattice-mig-sn` |
| `GATEWAY_API_CHANNEL` | CRD channel — must be `experimental` for TLSRoute | `experimental` |
| `LATTICE_HTTPS_PORT` / `LATTICE_TLS_PASSTHROUGH_PORT` | Listener ports (effectively immutable once created) | `443` / `8443` |
| `SIGV4_UPSTREAM_SCHEME` | Must match the target listener or the proxy returns 502 | `https` |
| `LATTICE_INVOKE_RESOURCE` | IAM Invoke scope — lab default is broad, tighten for production | `*` |

Reproduction prerequisites (missing any of these fails in hard-to-diagnose ways):
experimental-channel CRDs, manual GatewayClass, per-pod IRSA before app manifests, and the
Lattice managed prefix lists (IPv4 + IPv6) allowed on the cluster SG.

## Project Structure

```text
appmesh-migration/
  appmesh/           # AS-IS (blue): Mesh/VirtualNode/VirtualService templates, controller, IRSA
  lattice/           # TO-BE: GatewayClass/Gateway/HTTPRoute/IAMAuthPolicy templates, controller
  bluegreen/         # Blue/green: green stack, edge harness, switch-edge.sh, backend-tls
  sigv4-inject/      # Optional sigv4-proxy auto-injection (admission controller)
  scripts/           # env.sh, render.sh, migrate.sh, rollback.sh, dashboard, measure-cutover
  docs/              # architecture, migration-procedure, ADRs, runbooks, reference layers
  tests/             # Harness test suite (bash tests/run-all.sh)
  rendered/          # render.sh output (gitignored, always regenerable)
  MIGRATION-GUIDE.md # Measured results and analysis (Korean)
```

## Testing

```bash
bash tests/run-all.sh                  # 90+ harness tests (hooks, structure, secret patterns,
                                       # env-var coverage between templates and .env.example)
bash scripts/measure-cutover.sh 10 0.2 # live smoke: 10 requests through the edge (read-only)
```

## Cost Overview

- **EKS**: control plane hourly fee + 2× `t3.xlarge` managed nodes are the fixed baseline.
- **Double stack during transition**: green duplicates blue's pods until Phase 6 cleanup —
  plan the overlap window.
- **VPC Lattice**: per-hour per-service + data processing charges while green routes exist;
  removed completely by `rollback.sh`.
- **App Mesh**: no service charge (Envoy sidecar consumes pod resources instead).
- **Cloud Map**: per registered instance + query charges until Phase 6.

## Contributing

1. Fork the repository
2. Create your branch (`git checkout -b feat/amazing-feature`)
3. Commit changes (`git commit -m 'feat: add amazing feature'`)
4. Push to the branch (`git push origin feat/amazing-feature`)
5. Open a Pull Request

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `test:`, `chore:`, ...).

## License

No license has been declared for this project. Until a license is added, all rights are reserved by the author.

## Contact

- Maintainer: [whchoi98](https://github.com/whchoi98)
- Issues: https://github.com/whchoi98/appmesh-migration/issues
- Email: whchoi98@gmail.com

---

<a id="korean"></a>

# 한국어

## 개요

이 랩은 3-tier 데모 앱(frontend → backend/cache)을 AWS App Mesh(Envoy 사이드카 + Cloud Map)에서
Amazon VPC Lattice(Gateway API Controller + SigV4/IAMAuthPolicy)로 실제 EKS 1.33 클러스터에서
이전합니다. 권장 경로는 blue/green입니다: 별도 네임스페이스에 green 스택을 병행 구축하고
진입점만 전환합니다 — blue를 건드리지 않으므로 DNS stale 구간이 없습니다. 이 저장소의 모든
단계·함정·수치는 실제 클러스터에서 검증했습니다 (전체 사이클 2회: 원복 → 마이그레이션 →
300요청 무실패 실측 → IAM 인증 → end-to-end TLS).

## 주요 기능

- **무실패 blue/green 전환** — blue(`demo`) 옆에 green(`demo-green`)을 세우고 edge만
  전환합니다. 실측: 전환·롤백 창을 포함해 269 + 300 + 300 요청 실패 0건.
- **plan/apply 오케스트레이션 (`scripts/migrate.sh`)** — 게이트가 내장된 10단계: 상태 감지
  멱등 재개(완료 단계 SKIP), 플레이스홀더 가드, Lattice 프로비저닝 창 폴링, upstream 색상
  검증(HTTP 200만으로 판정하지 않음), 실패 시 blue 자동 복귀.
- **전체 원복 (`scripts/rollback.sh`)** — fail-closed 게이트(비가역 라우트 삭제 전 edge 경로
  실측), 유한 finalizer 대기, IRSA 정리.
- **실시간 TUI 대시보드 (`scripts/migration-dashboard.sh`)** — 읽기 전용. 활성 색상이 표시되는
  트래픽 경로 다이어그램, IAM 인증 상태, Route 재생성 후 `--host` 스테일 감지, 클러스터
  상태에서 추론하는 10항목 마이그레이션 체크리스트.
- **무중단 측정 하네스 (`scripts/measure-cutover.sh`)** — 요청 수·간격 인자화, 요청별 실패
  인덱스, 실패 시 exit 1(파이프라인 게이트).
- **mTLS 대체 실측** — 신원이 인증서 SAN에서 Pod IAM Role로 전환: 무서명 403 / 호출자 신원
  200 / 타 신원 403. 선택적으로 Lattice→Pod 재암호화로 end-to-end TLS(Lattice 생성 도메인은
  ACM 불필요).

## 아키텍처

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

- edge(nginx 하네스, 실환경의 ALB/Route 53 대응)는 blue로는 Cloud Map DNS(http), green으로는
  Lattice 도메인(https + Host/SNI 재작성)으로 프록시합니다 — 전환은 graceful nginx reload이며
  양쪽 스택이 살아있는 동안 무손실입니다.
- 신원 모델: App Mesh mTLS의 인증서 SAN을 Pod IAM Role(IRSA)이 대체합니다. sigv4-proxy
  사이드카가 앱 무수정으로 서명하고 IAMAuthPolicy가 서비스 단위 인가를 강제합니다(호출자
  권한과 서비스 정책이 독립 적용 — defense in depth).
- 평문 TCP(redis)는 Lattice로 옮길 수 없습니다(SNI 기반 TLS passthrough만 지원, TCP 헬스체크
  미지원, passthrough에 IAMAuthPolicy 불가) — green의 cache는 ClusterIP를 유지합니다(ADR-002).

## 사전 요구 사항

- AWS CLI v2, 대상 계정/리전 자격 증명 (검증 환경: `ap-northeast-2`)
- kubectl (EKS 1.33 호환), eksctl, helm, envsubst (`yum install gettext`), openssl
- 프라이빗 서브넷을 가진 기존 VPC (eksctl 템플릿이 재사용) — 없으면 `cluster.yaml.tpl` 수정
- Gateway API CRD는 **experimental 채널** 필수(TLSRoute) — `lattice/install-controller.sh`가 처리

## 설치 방법

```bash
# Clone the repository
git clone https://github.com/whchoi98/appmesh-migration.git
cd appmesh-migration

# One-command environment check + .env scaffold + git hooks
bash scripts/setup.sh

# Fill in account/region/VPC/subnet/KMS values
$EDITOR .env

# Render all manifests (unresolved-variable guard included)
bash scripts/render.sh
```

인터페이스 VPC 엔드포인트를 쓰는 프라이빗 서브넷 계정에서는 클러스터 생성 직후 엔드포인트
SG에 신규 클러스터 SG의 443을 허용해야 합니다 — 누락 시 노드 부트스트랩이 실패합니다.
[docs/migration-procedure.md §2.4](docs/migration-procedure.md)를 참고합니다.

### 라이브 검증 기록

2026-08-24, `ap-northeast-2`의 실제 EKS 1.33 클러스터에서 전체 마이그레이션 사이클을
end-to-end로 2회 수행했습니다.

- **원복**: 전체 green 철거(정책 → 라우트 → 네임스페이스 → IRSA)가 약 75~90초. 비가역
  라우트 삭제 전에 edge 경로 실측(blue 경유 HTTP 200) 게이트를 통과해야 진행됩니다.
- **마이그레이션(1~8단계)**: IRSA CloudFormation과 Lattice 도메인 할당을 포함해 약 2.5분.
  중단된 실행은 완료 단계를 SKIP하며 재개됩니다.
- **무중단 측정**: 300요청 × 0.2s, 측정 창 안에서 전환 2회(green→blue→green) —
  **300/300 성공, 실패 0건** (1차 캠페인에서는 269/269).
- **IAM 인증**: 무서명 직접 호출 403 / 서명 200. 반영은 경로별로 전파됩니다 — 직접 경로가
  403으로 수렴한 뒤에도 edge 경로는 수십 초 늦게 수렴했습니다(실측, 폴링으로 판정).
- **End-to-end TLS**: client → Lattice(관리형 인증서, ACM 불필요) → pod(8443 TLS) 200.
- **프로비저닝 창 발견**: 신규 생성된 Lattice 서비스는 약 1분 안에서 connection reset/502
  (리스너 미준비) → 404(Host 미등록) → 200 순서로 수렴합니다. 모든 검증 단계가 이 창을
  폴링으로 통과합니다 — 생성 직후의 단발 검사는 유효한 검증이 아닙니다.

## 사용법

게이트·트러블슈팅을 포함한 전체 단계별 절차는
[docs/migration-procedure.md](docs/migration-procedure.md)에 있습니다. 요약:

```bash
# Phase 1 — AS-IS (blue): cluster + App Mesh + baseline
eksctl create cluster -f rendered/cluster.yaml
bash appmesh/install-controller.sh && bash appmesh/create-irsa.sh
bash scripts/render.sh && kubectl apply -f rendered/appmesh/

# Phase 2-3 — Lattice + blue/green cutover (steps auto-detected, resumable)
bash lattice/install-controller.sh
bash scripts/migrate.sh                       # plan only — shows done/pending steps
bash scripts/migrate.sh --apply               # steps 1-8: green stack, verify, edge, switch
bash scripts/migration-dashboard.sh --watch   # live traffic-path view (read-only)

# Measure the cutover (run switches in another terminal during the window)
bash scripts/measure-cutover.sh 300 0.2
bash bluegreen/switch-edge.sh blue && sleep 10 && bash bluegreen/switch-edge.sh green

# Phase 4+ — IAM auth (mTLS replacement) and end-to-end TLS
bash scripts/migrate.sh --apply --with-auth
bash scripts/migrate.sh --apply --with-tls

# Rollback at any time
bash bluegreen/switch-edge.sh blue            # instant traffic rollback (lossless)
bash scripts/rollback.sh --apply              # full green teardown (plan shown first)
```

## 환경 설정

모든 환경 의존값은 단일 `.env` 파일(커밋 금지)로 공급하며 `scripts/render.sh`가 모든
매니페스트에 주입합니다. 주요 변수 — 전체 주석 목록(약 50개 키)은 `.env.example` 참고:

| Variable | Description | Default |
|----------|-------------|---------|
| `AWS_ACCOUNT_ID` / `AWS_REGION` | 대상 계정과 리전 | (없음) |
| `CLUSTER_NAME` | EKS 클러스터 이름 | `appmesh-lattice-mig` |
| `VPC_ID`, `SUBNET_ID_AZ_A/B` | 기존 VPC와 프라이빗 서브넷 | (없음) |
| `SECRETS_KMS_KEY_ARN` | EKS secrets 암호화 KMS 키(계정/리전 교차 검증됨) | (없음) |
| `APP_NAMESPACE` / `GREEN_NAMESPACE` | blue / green 네임스페이스 | `demo` / `demo-green` |
| `CLOUDMAP_NAMESPACE` | Cloud Map 프라이빗 DNS 네임스페이스(blue 디스커버리) | `appmesh-test.local` |
| `SERVICE_NETWORK_NAME` | Gateway 이름 = Lattice Service Network | `appmesh-lattice-mig-sn` |
| `GATEWAY_API_CHANNEL` | CRD 채널 — TLSRoute 때문에 `experimental` 필수 | `experimental` |
| `LATTICE_HTTPS_PORT` / `LATTICE_TLS_PASSTHROUGH_PORT` | 리스너 포트(생성 후 사실상 불변) | `443` / `8443` |
| `SIGV4_UPSTREAM_SCHEME` | 대상 리스너와 불일치 시 프록시가 502 반환 | `https` |
| `LATTICE_INVOKE_RESOURCE` | IAM Invoke 범위 — 랩 기본값은 넓음, 프로덕션에서 축소 | `*` |

재현 전제 조건(누락 시 원인 파악이 어려운 실패): experimental 채널 CRD, GatewayClass 수동
생성, 앱 매니페스트 이전의 Pod별 IRSA, Lattice 관리형 prefix list(IPv4 + IPv6)의 클러스터
SG 허용.

## 프로젝트 구조

```text
appmesh-migration/
  appmesh/           # AS-IS (blue): Mesh/VirtualNode/VirtualService 템플릿, 컨트롤러, IRSA
  lattice/           # TO-BE: GatewayClass/Gateway/HTTPRoute/IAMAuthPolicy 템플릿, 컨트롤러
  bluegreen/         # blue/green: green 스택, edge 하네스, switch-edge.sh, backend-tls
  sigv4-inject/      # 선택: sigv4-proxy 자동 주입 (admission controller)
  scripts/           # env.sh, render.sh, migrate.sh, rollback.sh, dashboard, measure-cutover
  docs/              # architecture, migration-procedure, ADR, runbook, reference 레이어
  tests/             # 하네스 테스트 스위트 (bash tests/run-all.sh)
  rendered/          # render.sh 산출물 (gitignore, 항상 재생성 가능)
  MIGRATION-GUIDE.md # 실측 결과와 분석 (한국어)
```

## 테스트

```bash
bash tests/run-all.sh                  # 하네스 테스트 90+개 (hooks, 구조, 시크릿 패턴,
                                       # 템플릿↔.env.example 환경변수 커버리지)
bash scripts/measure-cutover.sh 10 0.2 # 라이브 스모크: edge 경유 10요청 (읽기 전용)
```

## 비용 개요

- **EKS**: 컨트롤 플레인 시간당 요금 + `t3.xlarge` 관리형 노드 2대가 고정 기본 비용입니다.
- **전환 기간 이중 스택**: Phase 6 정리 전까지 green이 blue의 pod를 복제합니다 — 중첩
  기간을 계획에 반영합니다.
- **VPC Lattice**: green 라우트가 존재하는 동안 서비스당 시간 요금 + 데이터 처리 요금.
  `rollback.sh`가 완전히 제거합니다.
- **App Mesh**: 서비스 자체 과금 없음(대신 Envoy 사이드카가 pod 리소스를 소비).
- **Cloud Map**: Phase 6까지 등록 인스턴스당 + 쿼리 요금.

## 기여 방법

1. Fork the repository
2. Create your branch (`git checkout -b feat/amazing-feature`)
3. Commit changes (`git commit -m 'feat: add amazing feature'`)
4. Push to the branch (`git push origin feat/amazing-feature`)
5. Open a Pull Request

커밋 메시지는 [Conventional Commits](https://www.conventionalcommits.org/) 규약(`feat:`, `fix:`, `docs:`, `test:`, `chore:` 등)을 따릅니다.

## 라이선스

이 프로젝트는 아직 라이선스가 선언되지 않았습니다. 라이선스가 추가되기 전까지 모든 권리는 작성자에게 있습니다.

## 연락처

- Maintainer: [whchoi98](https://github.com/whchoi98)
- Issues: https://github.com/whchoi98/appmesh-migration/issues
- Email: whchoi98@gmail.com
