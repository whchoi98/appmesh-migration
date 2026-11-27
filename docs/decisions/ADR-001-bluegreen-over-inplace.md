# ADR-001: Blue/green cutover over in-place migration

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

## Status
Accepted

## Context
App Mesh reaches EOL on 2026-09-30. The demo app must move to VPC Lattice with minimal
request failures. Two migration strategies were tested on the live cluster.

## Options Considered

### Option 1: In-place cutover (replace frontend/backend in `demo`)
- **Pros**: No duplicate stack cost, no cold cache.
- **Cons**: Measured DNS blackhole of 4.5–5 min (Cloud Map A-record TTL 300s; HTTP 000 after
  Envoy drain). Lowering TTL to 30s still leaves ~36s of failures.

### Option 2: Blue/green (build green stack in `demo-green`, switch entry point only)
- **Pros**: Measured 0 failures across cutover and rollback — 269 requests in the first
  campaign, re-verified with 300 requests × 2 full cycles (2026-08-24). `demo` is never
  modified (no mesh label on green namespace → no sidecar injection, no Cloud Map registration),
  so there is no DNS-stale window and rollback is instant.
- **Cons**: Double-stack cost during transition; green redis starts with a cold cache.

## Decision
Adopt blue/green (Option 2). Keep in-place documented as a fallback with mandatory
Cloud Map TTL reduction beforehand.

## Consequences

### Positive
- Zero-failure cutover and instant rollback (`bash bluegreen/switch-edge.sh blue`).

### Negative
- Cold cache on green; double infrastructure during the transition window.

## References
- MIGRATION-GUIDE.md §3-2 (DNS stale measurements), Appendix C (blue/green measurements)

---

<a id="korean"></a>

# 한국어

## 상태
승인됨

## 배경
App Mesh 는 2026-09-30 지원 종료된다. 데모 앱을 요청 실패를 최소화하며 VPC Lattice 로
이전해야 하며, 두 전환 전략을 실제 클러스터에서 실측했다.

## 검토한 옵션

### 옵션 1: in-place 전환 (`demo` 안에서 frontend/backend 교체)
- **장점**: 이중 스택 비용 없음, cold cache 없음.
- **단점**: DNS 블랙홀 4.5~5분 실측 (Cloud Map A 레코드 TTL 300s; Envoy drain 후 HTTP 000).
  TTL 을 30s 로 낮춰도 약 36초의 실패가 남는다.

### 옵션 2: blue/green (`demo-green` 에 green 스택 구축, 진입점만 전환)
- **장점**: 전환·롤백 실패 0건 실측 — 1차 269요청, 재검증 300요청 × 전체 사이클 2회
  (2026-08-24). `demo` 를 건드리지 않아(green 네임스페이스에
  mesh 라벨 없음 → 사이드카 미주입·Cloud Map 미등록) DNS stale 구간이 없고 롤백이 즉시다.
- **단점**: 전환 기간 이중 스택 비용; green redis 는 빈 캐시로 시작.

## 결정
blue/green(옵션 2)을 채택한다. in-place 는 Cloud Map TTL 사전 하향을 필수 조건으로
fallback 으로만 문서화한다.

## 영향

### 긍정적
- 무실패 전환과 즉시 롤백 (`bash bluegreen/switch-edge.sh blue`).

### 부정적
- green 의 cold cache; 전환 기간 동안 인프라 이중화.

## 참고 자료
- MIGRATION-GUIDE.md §3-2 (DNS stale 실측), 부록 C (blue/green 실측)
