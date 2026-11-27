# Changelog

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-08-24

### Added
- Add the App Mesh (blue) and VPC Lattice (green) manifest template stacks with the
  `.env` → envsubst rendering pipeline (allowlist substitution, deferred-value auto-lookup
  with sentinels, unresolved-variable guard)
- Add blue/green migration orchestration with plan/apply lifecycle, state-detected idempotent
  resume, placeholder guards, and automatic blue fallback on failed cutover (`scripts/migrate.sh`)
- Add full-teardown rollback with fail-closed gates, an edge-path live check before the
  irreversible route deletion, and bounded finalizer waits (`scripts/rollback.sh`)
- Add a read-only live migration dashboard: traffic-path diagram with active color, IAM-auth
  state, stale sigv4 `--host` detection, and a cluster-inferred checklist (`scripts/migration-dashboard.sh`)
- Add a parameterized zero-downtime cutover measurement tool with per-request failure indices
  (`scripts/measure-cutover.sh`) — measured 300/300 success with two switches inside the window
- Add IAM authentication as the mTLS replacement (sigv4-proxy sidecar + IAMAuthPolicy) with
  convergence-polled verification: unsigned 403 / signed 200 / other identity 403
- Add Lattice→Pod re-encryption for end-to-end TLS (`bluegreen/07-backend-tls.yaml.tpl`,
  `bluegreen/create-backend-tls-cert.sh`) — no ACM needed for the Lattice-generated domain
- Add optional sigv4-proxy auto-injection with webhook safety patches (failurePolicy=Ignore +
  namespaceSelector, fail-closed patch verification) and an injection-gap detector (`sigv4-inject/`)
- Add the documentation set: bilingual architecture doc, detailed migration procedure,
  ADR-001/002, cutover runbook, reference layers, and a 90+ test harness suite

### Changed
- Reorganize Gateway listeners to `http:80` / `https:443` (Terminate, no ACM) / `tls:8443`
  (Passthrough); parameterize listener ports and the sigv4 upstream scheme in `.env`
- Switch every running edge pod on cutover instead of an arbitrary single pod (`bluegreen/switch-edge.sh`)
- Rewrite README and CHANGELOG in the bilingual overview format; the detailed runbook moved
  to `docs/migration-procedure.md`

### Fixed
- Replace one-shot verifications vulnerable to the Lattice provisioning window (connection
  reset/502 → 404 → 200, ~1 minute measured) with polling in the green-path and
  end-to-end TLS checks
- Poll the edge path until IAMAuthPolicy enforcement converges to 403 — enforcement
  propagates per path/connection (measured), so a one-shot check right after apply misreads
- Exclude Terminating pods (deletionTimestamp set, phase still Running) from edge pod
  selection across the switch/orchestration/dashboard scripts

[Unreleased]: https://github.com/whchoi98/appmesh-migration/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/whchoi98/appmesh-migration/releases/tag/v0.1.0

---

<a id="korean"></a>

# 한국어

이 프로젝트의 모든 주요 변경 사항은 이 파일에 기록됩니다.
이 문서는 [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)를 기반으로 하며,
[Semantic Versioning](https://semver.org/spec/v2.0.0.html)을 따릅니다.

## [Unreleased]

## [0.1.0] - 2026-08-24

### Added
- App Mesh(blue)·VPC Lattice(green) 매니페스트 템플릿 스택과 `.env` → envsubst 렌더링
  파이프라인 추가 (allowlist 치환, 지연 확정 값 자동 조회 + 센티널, 미치환 변수 가드)
- plan/apply 라이프사이클·상태 감지 멱등 재개·플레이스홀더 가드·전환 실패 시 blue 자동
  복귀를 갖춘 blue/green 마이그레이션 오케스트레이션 추가 (`scripts/migrate.sh`)
- fail-closed 게이트, 비가역 라우트 삭제 전 edge 경로 실측, 유한 finalizer 대기를 갖춘
  전체 원복 추가 (`scripts/rollback.sh`)
- 읽기 전용 실시간 마이그레이션 대시보드 추가: 활성 색상 트래픽 경로 다이어그램, IAM 인증
  상태, sigv4 `--host` 스테일 감지, 클러스터 추론 체크리스트 (`scripts/migration-dashboard.sh`)
- 요청별 실패 인덱스를 보고하는 무중단 전환 측정 도구 추가 (`scripts/measure-cutover.sh`) —
  측정 창 내 전환 2회 포함 300/300 성공 실측
- mTLS 대체 IAM 인증 추가 (sigv4-proxy 사이드카 + IAMAuthPolicy), 수렴 폴링 검증:
  무서명 403 / 서명 200 / 타 신원 403
- end-to-end TLS를 위한 Lattice→Pod 재암호화 추가 (`bluegreen/07-backend-tls.yaml.tpl`,
  `bluegreen/create-backend-tls-cert.sh`) — Lattice 생성 도메인은 ACM 불필요
- 웹훅 안전장치 패치(failurePolicy=Ignore + namespaceSelector, fail-closed 패치 검증)와
  주입 누락 탐지기를 갖춘 선택적 sigv4-proxy 자동 주입 추가 (`sigv4-inject/`)
- 문서 세트 추가: 이중언어 아키텍처 문서, 마이그레이션 상세 절차서, ADR-001/002,
  전환 런북, reference 레이어, 90+개 하네스 테스트 스위트

### Changed
- Gateway 리스너를 `http:80` / `https:443`(Terminate, ACM 불필요) / `tls:8443`(Passthrough)
  으로 재편, 리스너 포트와 sigv4 upstream 스킴을 `.env`로 파라미터화
- 전환 시 임의 단일 pod 대신 실행 중인 모든 edge pod 전환 (`bluegreen/switch-edge.sh`)
- README·CHANGELOG를 이중언어 개요 포맷으로 재작성, 상세 런북은
  `docs/migration-procedure.md`로 이동

### Fixed
- Lattice 프로비저닝 창(connection reset/502 → 404 → 200, 약 1분 실측)에 취약한 단발
  검증을 green 경로·end-to-end TLS 검사에서 폴링으로 교체
- IAMAuthPolicy 반영이 경로/커넥션별로 전파되는 실측에 따라 edge 경로의 403 수렴까지
  폴링 — apply 직후 단발 검사는 오판
- edge pod 선택에서 Terminating pod(deletionTimestamp 설정, phase는 Running 유지) 제외 —
  전환/오케스트레이션/대시보드 스크립트 공통 적용

[Unreleased]: https://github.com/whchoi98/appmesh-migration/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/whchoi98/appmesh-migration/releases/tag/v0.1.0
