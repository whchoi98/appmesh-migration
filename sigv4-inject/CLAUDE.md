# sigv4-inject Module (선택 · 자동 주입)

## Role
aws-sigv4-proxy-admission-controller 로 어노테이션 기반 sigv4-proxy 사이드카 자동 주입.
수동 방식(bluegreen/04)과의 비교·실측은 MIGRATION-GUIDE 부록 D.

## Key Files
- `install-controller.sh` — 2단계 안전 설치: 컨트롤러 Ready 후 웹훅에 failurePolicy=Ignore +
  namespaceSelector 패치 (치환 검증 + apply 후 클러스터 실값 2차 검증, fail-closed)
- `frontend-autoinject.yaml.tpl` — 어노테이션 6줄 주입 예시 (**pod template** metadata 에 넣어야 함)
- `check-injection.sh` — 주입 누락 탐지 (status 어노테이션 AND 컨테이너명, 누락 시 exit 1)

## Rules
- 주입 프록시 포트는 **:8005 하드코딩** (수동 방식은 8080) — BACKEND_URL 을 방식에 맞출 것
- 컨트롤러 이미지는 `.env` 의 digest 고정본 사용 — 차트 기본 1.0 은 upstream-url-scheme /
  unsigned-payload 어노테이션을 무시해 502
- failurePolicy=Ignore 의 대가: 컨트롤러 다운 중 생성된 Pod 는 사이드카 없이 조용히 Ready —
  배포 후 `check-injection.sh` 실행을 절차에 포함할 것
- 네임스페이스 라벨 `sigv4-proxy-injection=enabled` 가 주입 스위치 — 누락 시 주입 자체가 안 됨
