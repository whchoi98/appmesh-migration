# scripts Module (공용 도구)

## Role
환경 로딩·렌더링·오케스트레이션·시각화 인프라. 모든 스크립트는 `env.sh` 를 source 한다.

## Key Files
- `env.sh` — .env 로딩 + 형식/필수값/KMS 계정 검증 + `resolve_*` 헬퍼 (**단일 진실 원천**)
- `render.sh` — `*.yaml.tpl` → `rendered/`. envsubst allowlist, 3단 폴백(.env → kubectl → 센티널),
  미치환 `${VAR}` 가드
- `migrate.sh` — Phase 3-BG 10단계 오케스트레이션 (기본 dry-run, `--apply`, 완료 단계 SKIP,
  플레이스홀더 가드, 전환 실패 시 blue 자동 복귀)
- `rollback.sh` — 원복: 트래픽 blue 복귀 + green 전체 철거 (기본 dry-run, fail-closed 게이트)
- `migration-dashboard.sh` — 읽기 전용 TUI (`--watch`), 클러스터 상태에서 체크리스트 추론
- `measure-cutover.sh` — 전환 무중단 측정 (요청 수·간격 인자화, 부록 C 방식; 실패 시 exit 1)
- `grant-lattice-invoke.sh` — Invoke IAM 권한 (기본 dry-run)

## Rules
- 새 환경변수는 `.env.example` + `env.sh` REQUIRED_VARS 에 동시 추가
- 상태 변경 스크립트는 dry-run 기본 + `--apply` 패턴 유지
- kubectl watch 명령(wait/rollout status)에 `--request-timeout` 을 붙이지 말 것 (스트림 절단)
- `kubectl delete` 는 `--wait=false` + 유한 `kubectl wait` 로 분리 (finalizer 무한 대기 방지)
- jsonpath 로 옵셔널 필드 출력 시 후행 공백 주의 — awk 필드 재구성으로 정규화
- edge pod 선택은 `resolve_edge_pod` (Terminating 제외 + 최신 생성) 를 재사용
