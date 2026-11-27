# Runbook: Blue/Green Cutover and Rollback

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

## Overview
Switch traffic from the App Mesh stack (blue, `demo`) to the VPC Lattice stack
(green, `demo-green`) with zero request failures, and roll back when needed.

## When to Use
- Executing the App Mesh → Lattice migration (recommended path).
- Rolling traffic back to blue after an incident on green.
- Tearing down the green stack entirely (full restore).

## Prerequisites
- `.env` filled from `.env.example`; `bash scripts/render.sh` succeeds.
- kubectl access to the cluster; Gateway API Controller installed
  (`bash lattice/install-controller.sh`).

## Procedure

### 1. Plan (no changes)
```bash
bash scripts/migrate.sh                      # detects done/pending steps
bash scripts/migration-dashboard.sh          # current traffic path
```

### 2. Cutover
```bash
bash scripts/migrate.sh --apply              # steps 1-8; done steps are skipped
# optional hardening:
bash scripts/migrate.sh --apply --with-auth  # IAMAuthPolicy (edge harness will get 403 — documented)
bash scripts/migrate.sh --apply --with-tls   # Lattice→Pod re-encryption (backend-tls)
```

### 3. Measure (before enabling auth)
```bash
# Terminal A — 300 requests × 0.2s; exit 1 on any failure
bash scripts/measure-cutover.sh 300 0.2
# Terminal B — switch inside the measurement window
bash bluegreen/switch-edge.sh blue && sleep 10 && bash bluegreen/switch-edge.sh green
```

### 4. Watch
```bash
bash scripts/migration-dashboard.sh --watch  # GREEN should be ACTIVE
```

## Verification
- [ ] Dashboard shows traffic path GREEN · ACTIVE
- [ ] `measure-cutover.sh` reports 0 failures (measured before auth is applied)
- [ ] Checklist item "트래픽 전환 → green" is checked
- [ ] Blue path still returns 200 (rollback safety):
      `kubectl -n demo exec deploy/frontend -c app -- curl -s -o /dev/null -w '%{http_code}' http://backend.appmesh-test.local/`

## Rollback
```bash
bash bluegreen/switch-edge.sh blue           # instant traffic rollback (lossless)
bash scripts/rollback.sh                     # full teardown plan
bash scripts/rollback.sh --apply             # full teardown (confirm prompt; Lattice domain
                                             # changes on recreation — re-render handles it)
```

## Notes
- migrate.sh auto-reverts the edge to blue if post-switch verification fails.
- IAMAuthPolicy enforcement propagates per path/connection: right after apply, a direct
  unsigned call may already return 403 while the edge path still returns 200 for tens of
  seconds (measured 2026-08-24). migrate.sh polls until the edge converges to 403.
- Newly created Lattice services have a provisioning window (~1 min, measured): connection
  reset/502 while the listener readies, then 404 until the Host registration reaches the
  shared data plane, then 200. migrate.sh verification steps poll through this window.
- Last verified: 2026-08-24 (full cycle: rollback → migrate → 300-request zero-failure
  measurement → auth → e2e TLS)

---

<a id="korean"></a>

# 한국어

## 개요
App Mesh 스택(blue, `demo`)에서 VPC Lattice 스택(green, `demo-green`)으로 요청 실패 없이
트래픽을 전환하고, 필요 시 롤백합니다.

## 사용 시점
- App Mesh → Lattice 마이그레이션 실행 (권장 경로).
- green 장애 시 blue 로 트래픽 롤백.
- green 스택 전체 철거 (완전 원복).

## 사전 요구 사항
- `.env.example` 기반으로 `.env` 작성; `bash scripts/render.sh` 성공.
- 클러스터 kubectl 접근; Gateway API Controller 설치됨
  (`bash lattice/install-controller.sh`).

## 절차

### 1. 계획 확인 (변경 없음)
```bash
bash scripts/migrate.sh                      # 완료/대기 단계 감지
bash scripts/migration-dashboard.sh          # 현재 트래픽 경로
```

### 2. 전환
```bash
bash scripts/migrate.sh --apply              # 1~8단계; 완료 단계는 SKIP
# 선택적 강화:
bash scripts/migrate.sh --apply --with-auth  # IAMAuthPolicy (edge 하네스는 403 — 문서화된 제약)
bash scripts/migrate.sh --apply --with-tls   # Lattice→Pod 재암호화 (backend-tls)
```

### 3. 무중단 측정 (인증 적용 전)
```bash
# 터미널 A — 300회 × 0.2s; 실패 시 exit 1
bash scripts/measure-cutover.sh 300 0.2
# 터미널 B — 측정 창 안에서 전환
bash bluegreen/switch-edge.sh blue && sleep 10 && bash bluegreen/switch-edge.sh green
```

### 4. 관찰
```bash
bash scripts/migration-dashboard.sh --watch  # GREEN 이 ACTIVE 여야 함
```

## 검증
- [ ] 대시보드 트래픽 경로가 GREEN · ACTIVE
- [ ] `measure-cutover.sh` 실패 0건 (인증 적용 전 측정분)
- [ ] 체크리스트 "트래픽 전환 → green" 항목 ✔
- [ ] blue 경로가 여전히 200 (롤백 안전성):
      `kubectl -n demo exec deploy/frontend -c app -- curl -s -o /dev/null -w '%{http_code}' http://backend.appmesh-test.local/`

## 롤백
```bash
bash bluegreen/switch-edge.sh blue           # 즉시 트래픽 롤백 (무손실)
bash scripts/rollback.sh                     # 전체 철거 계획
bash scripts/rollback.sh --apply             # 전체 철거 (확인 프롬프트; 재생성 시 Lattice
                                             # 도메인이 바뀜 — 재렌더링이 자동 반영)
```

## 참고
- migrate.sh 는 전환 후 검증 실패 시 edge 를 blue 로 자동 복귀시킵니다.
- IAMAuthPolicy 는 경로/커넥션별로 순차 반영됩니다: apply 직후 직접 무서명 호출은 403인데
  edge 경로는 수십 초간 200이 유지될 수 있습니다 (2026-08-24 실측). migrate.sh 가 edge 의
  403 수렴까지 폴링합니다.
- 신규 생성된 Lattice 서비스에는 프로비저닝 창(~1분, 실측)이 있습니다: 리스너 준비 전에는
  connection reset/502, Host 등록이 데이터플레인에 전파되기 전에는 404, 이후 200.
  migrate.sh 의 검증 단계들이 이 창을 폴링으로 통과합니다.
- 최종 검증일: 2026-08-24 (전체 사이클: 원복 → 마이그레이션 → 300요청 무실패 실측 → 인증 → e2e TLS)
