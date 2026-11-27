# Project Context

## Overview

AWS App Mesh(EOL 2026-09-30) → Amazon VPC Lattice 마이그레이션을 실제 EKS 클러스터에서
전 단계 실행·실측 검증하는 랩 환경이자 런북. demo 네임스페이스(blue, App Mesh + Cloud Map)와
demo-green 네임스페이스(green, VPC Lattice + SigV4)를 병행 구축하고 진입점(edge)만 전환하는
blue/green 방식이 권장 경로다. 모든 실측 결과와 함정은 `MIGRATION-GUIDE.md`에, 실행 절차는
`README.md`에 기록되어 있다.

## Tech Stack

- **셸**: bash (`set -euo pipefail`), envsubst 기반 템플릿 렌더링
- **Kubernetes**: EKS 1.33 (eksctl), Gateway API (experimental 채널 — TLSRoute 필요)
- **AS-IS**: AWS App Mesh (Envoy sidecar) + Cloud Map
- **TO-BE**: Amazon VPC Lattice (aws-application-networking-k8s 컨트롤러) + aws-sigv4-proxy + IAMAuthPolicy
- **도구**: kubectl, eksctl, helm, aws CLI, openssl

## Project Structure

```
appmesh/         - AS-IS App Mesh 스택 (Mesh/VirtualNode/VirtualService, 컨트롤러·IRSA 설치)
lattice/         - TO-BE Lattice 스택 (GatewayClass/Gateway/HTTPRoute/IAMAuthPolicy, 번호 = 적용 순서)
bluegreen/       - blue/green 전환 (demo-green 스택, edge 하네스, switch-edge.sh)
sigv4-inject/    - sigv4-proxy 사이드카 자동 주입 (admission controller, 선택)
scripts/         - env.sh(공용), render.sh, grant-lattice-invoke.sh, migrate.sh, rollback.sh,
                   migration-dashboard.sh, measure-cutover.sh, setup.sh, install-hooks.sh
rendered/        - render.sh 산출물 (gitignore, 항상 재생성 가능)
docs/            - architecture, migration-procedure(상세 절차서), onboarding, ADR, runbook, reference
tests/           - 하네스 검증 (bash tests/run-all.sh)
.claude/         - Claude 설정, hooks, skills, commands, agents
```

## Conventions

- 매니페스트는 전부 `*.yaml.tpl` 템플릿 — 환경값은 `.env`에서 `scripts/render.sh`가 주입한다.
  **rendered/ 를 직접 편집하지 말 것** (렌더 시 전체 삭제·재생성됨)
- 상태 변경 스크립트는 **기본 dry-run + `--apply`** 패턴 (grant-lattice-invoke.sh, migrate.sh, rollback.sh)
- `Gateway` 는 `lattice/01-gateway.yaml.tpl` **단일 정의** — 라우트는 parentRefs 로만 참조
- `*_NOT_RESOLVED_YET` 플레이스홀더는 선행 리소스(IRSA, Route) 부재 시의 **정상 상태**다.
  결함으로 취급하지 말고, apply 경로에서만 가드로 차단한다 (migrate.sh 의 guard_no_placeholder)
- demo(blue)는 폐기 시점까지 App Mesh 로 유지 — blue/green 설계상 demo 를 건드리지 않는다
- 셸 주석은 한국어, 실측으로 확인한 함정은 "실측" 표기와 함께 매니페스트 헤더 주석에 기록
- kubectl 호출은 `--request-timeout` 을 붙이되, **wait/rollout 등 watch 명령에는 붙이지 않는다**
  (자체 `--timeout` 이 상한 — 15s request-timeout 이 watch 스트림을 끊는다)

## Key Commands

```bash
bash scripts/render.sh                       # .env → rendered/ 렌더링 + 미치환 변수 검사
bash scripts/migrate.sh                      # blue/green 마이그레이션 계획 (변경 없음)
bash scripts/migrate.sh --apply              # 실행 — 완료 단계 SKIP, --with-auth/--with-tls 선택
bash scripts/migration-dashboard.sh --watch  # 전환 상태 실시간 시각화 (읽기 전용)
bash bluegreen/switch-edge.sh {blue|green}   # 즉시 트래픽 전환/롤백
bash scripts/measure-cutover.sh 300 0.2      # 전환 무중단 측정 (edge 경유 연속 요청 집계)
bash scripts/rollback.sh                     # 원복 계획 (--apply 시 green 전체 철거)
bash tests/run-all.sh                        # 하네스 테스트
```

<!-- AUTO-MANAGED:references -->
## Implementation References

| Layer | Doc |
|---|---|
| Infrastructure | [docs/reference/infrastructure.md](docs/reference/infrastructure.md) |
| IaC | [docs/reference/iac.md](docs/reference/iac.md) |
| Security | [docs/reference/security.md](docs/reference/security.md) |

<!-- /AUTO-MANAGED:references -->

---

## Auto-Sync Rules

Rules below are applied automatically after Plan mode exit and on major code changes.

### Post-Plan Mode Actions
After exiting Plan mode (`/plan`), before starting implementation:

1. **Architecture decision made** -> Update `docs/architecture.md`
2. **Technical choice/trade-off made** -> Create `docs/decisions/ADR-NNN-title.md`
3. **New module added** -> Create `CLAUDE.md` in that module directory
4. **Operational procedure defined** -> Create runbook in `docs/runbooks/`
5. **Changes needed in this file** -> Update relevant sections above

### Code Change Sync Rules
- `appmesh/`, `lattice/`, `bluegreen/`, `sigv4-inject/`, `scripts/` 하위 새 디렉토리 -> `CLAUDE.md` 동반 생성
- 매니페스트(`*.yaml.tpl`) 구조 변경 -> `docs/architecture.md` 갱신
- 새 환경변수 추가 -> `.env.example` + `scripts/env.sh` REQUIRED_VARS 동기화
- 마이그레이션 절차 변경 -> `README.md` Phase 절차와 `scripts/migrate.sh` 단계 동기화

### ADR Numbering
Find the highest number in `docs/decisions/ADR-*.md` and increment by 1.
Format: `ADR-NNN-concise-title.md`
