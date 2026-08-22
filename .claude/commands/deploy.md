---
description: Run the blue/green migration (this project's "deploy") following project runbooks
allowed-tools: Read, Bash(bash scripts/migrate.sh:*), Bash(bash scripts/migration-dashboard.sh:*), Bash(bash scripts/render.sh:*), Bash(kubectl get:*), Glob
---

# Deploy (= blue/green 마이그레이션 실행)

이 프로젝트의 "배포"는 앱 릴리스가 아니라 **App Mesh → Lattice 트래픽 전환**이다.
클러스터 상태를 바꾸는 작업이므로 반드시 계획 확인 → 사용자 승인 → 실행 순서를 지킨다.

## Step 1: Pre-Deploy Checks

1. Verify working tree is clean: `git status`
2. 계획 확인 (변경 없음): `bash scripts/migrate.sh`
3. 현재 상태 확인: `bash scripts/migration-dashboard.sh`
4. Check runbook: `ls docs/runbooks/bluegreen-cutover.md`

## Step 2: Follow Runbook

`docs/runbooks/bluegreen-cutover.md` 의 절차를 따른다. 핵심:

```bash
bash scripts/migrate.sh --apply              # 완료 단계는 SKIP — 사용자 승인 후에만 실행
bash scripts/migrate.sh --apply --with-auth  # IAMAuthPolicy 포함 (edge 하네스는 403 됨)
```

**주의**: `--apply` 는 사용자가 명시적으로 요청했을 때만 실행한다.

## Step 3: Verify

After cutover:
- `bash scripts/migration-dashboard.sh` — 트래픽 경로가 GREEN ACTIVE 인지
- 체크리스트에서 전환 단계 ✔ 확인

## Step 4: Summary

Display:
- 전환 결과 (어느 단계까지 완료, edge upstream 색상)
- 즉시 롤백 명령: `bash bluegreen/switch-edge.sh blue`
- 전체 원복 명령: `bash scripts/rollback.sh`

## Error Recovery

### If pre-deploy checks fail (Step 1)
- `.env` 누락: `cp .env.example .env` 후 값 채우기
- 클러스터 접근 불가: kubeconfig / VPN 확인

### If cutover fails (Step 2/3)
migrate.sh 가 검증 실패 시 자동으로 blue 복귀를 시도한다. 추가 확인:
- sigv4-proxy 로그: `kubectl -n demo-green logs deploy/frontend -c sigv4-proxy`
- Lattice 도메인: `kubectl -n demo-green get httproute backend -o yaml`

### Rollback
```bash
bash bluegreen/switch-edge.sh blue    # 즉시 트래픽만 (무손실)
bash scripts/rollback.sh --apply      # green 스택 전체 철거 (도메인 변경 경고 확인)
```
