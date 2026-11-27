# Developer Onboarding

## Quick Start

### 1. Prerequisites
- [ ] AWS CLI v2 (자격 증명 구성 완료 — 검증 환경: ap-northeast-2)
- [ ] kubectl (EKS 1.33 호환), eksctl, helm
- [ ] envsubst (`yum install gettext`), openssl
- [ ] 대상 EKS 클러스터 kubeconfig 접근 권한

### 2. Setup
```bash
bash scripts/setup.sh          # 도구 확인 + .env 생성 + hooks 설치
$EDITOR .env                   # 계정/리전/VPC/서브넷/KMS 값 채우기
bash scripts/render.sh         # 템플릿 렌더링 + 미치환 변수 검사
```

### 3. Verify
```bash
bash tests/run-all.sh                        # 하네스 테스트
bash scripts/migration-dashboard.sh          # 클러스터 접근 + 현재 마이그레이션 상태 (읽기 전용)
```

## Project Overview
- Read `CLAUDE.md` for project context and conventions
- Read `README.md` — 프로젝트 개요 (EN/KR)
- Read `docs/migration-procedure.md` — **마이그레이션 상세 절차서** (게이트·함정·트러블슈팅)
- Read `MIGRATION-GUIDE.md` — 실측 기반 마이그레이션 가이드 (수치와 근거)
- Read `docs/architecture.md` for system design
- Review `docs/decisions/` for architectural decisions, `docs/runbooks/` for operations

## Development Workflow
- Branch naming: `feat/`, `fix/`, `docs/`, `refactor/`
- Commit convention: Conventional Commits
- 매니페스트 수정은 `*.yaml.tpl` 에서만 — `rendered/` 는 직접 편집 금지
- 상태 변경 스크립트는 dry-run(계획) 확인 후 `--apply`

## Key Concepts
- **blue/green**: `demo`(App Mesh) 무변경 + `demo-green`(Lattice) 병행 구축 + edge 전환
- **플레이스홀더**: `*_NOT_RESOLVED_YET` 는 선행 리소스 부재 시의 정상 상태 (재렌더링으로 해소)
- **SigV4 신원**: mTLS 인증서 SAN → Pod IAM Role(IRSA). 무서명 403 / 서명 200 / 타 신원 403
- **평문 TCP**: Lattice 전환 불가 — cache 는 ClusterIP 유지 (ADR-002)

## Troubleshooting
- 노드 부트스트랩 실패: VPC 엔드포인트 SG 에 클러스터 SG 443 허용 필요 (README "사전 체크")
- sigv4-proxy 502: `--upstream-url-scheme` 이 Gateway 리스너와 불일치 (README 주의사항)
- edge 426: HTTP/1.0 프록시 → `proxy_http_version 1.1` 필요

## Resources
- README.md / MIGRATION-GUIDE.md (본 저장소)
- docs/reference/ — 레이어별 구현 상세 (infrastructure / iac / security)
