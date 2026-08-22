# ADR-002: Keep plaintext TCP cache on ClusterIP (not Lattice)

<a href="#english"><img src="https://img.shields.io/badge/lang-English-blue.svg" alt="English"></a>
<a href="#korean"><img src="https://img.shields.io/badge/lang-한국어-red.svg" alt="Korean"></a>

---

<a id="english"></a>

# English

## Status
Accepted

## Context
The demo app has a plaintext TCP dependency (redis:6379) that App Mesh routed via a TCP
VirtualNode listener. VPC Lattice has no plaintext TCP listener; the closest option is
TLS passthrough (TLSRoute, experimental channel).

## Options Considered

### Option 1: TLS passthrough via TLSRoute
- **Pros**: Keeps traffic on Lattice.
- **Cons**: Measured constraints — routing is SNI-based (client SNI must match TLSRoute
  hostnames; mismatch = exit 35), the backend itself must speak TLS (confirmed with a
  TLS-terminating control backend; plaintext redis fails), TCP health checks unsupported,
  and IAMAuthPolicy (SigV4) cannot apply to passthrough.

### Option 2: Keep cache as in-cluster ClusterIP
- **Pros**: Zero change for same-cluster consumers; no TLS retrofit on redis.
- **Cons**: Cache is not on the mesh/Lattice data plane (acceptable — same-cluster only).

### Option 3: Move cache to external shared store (ElastiCache)
- **Pros**: Solves cold-cache on blue/green too.
- **Cons**: Out of scope for this lab; infra cost.

## Decision
Option 2 for same-cluster traffic (encoded in `bluegreen/02-cache.yaml.tpl` as the default
design). Option 3 is the recommended production direction when cache must be shared.

## Consequences

### Positive
- No forced TLS enablement on redis; simple and measured-safe.

### Negative
- Cross-VPC/cross-cluster cache access would need a different solution (TLS-enabled redis
  or ElastiCache).

## References
- MIGRATION-GUIDE.md Phase 5 (TLS passthrough measurements and control experiment)

---

<a id="korean"></a>

# 한국어

## 상태
승인됨

## 배경
데모 앱에는 평문 TCP 의존성(redis:6379)이 있고, App Mesh 에서는 TCP VirtualNode 리스너로
라우팅했다. VPC Lattice 에는 평문 TCP 리스너가 없으며 가장 가까운 대안은 TLS passthrough
(TLSRoute, experimental 채널)다.

## 검토한 옵션

### 옵션 1: TLSRoute 기반 TLS passthrough
- **장점**: 트래픽을 Lattice 위에 유지.
- **단점**: 실측 제약 — 라우팅이 SNI 기반(클라이언트 SNI 가 TLSRoute hostnames 와 불일치하면
  exit 35), 백엔드 자체가 TLS 를 말해야 함(TLS 종료 대조군으로 확정; 평문 redis 실패),
  TCP 헬스체크 미지원, passthrough 경로에 IAMAuthPolicy(SigV4) 적용 불가.

### 옵션 2: cache 를 클러스터 내부 ClusterIP 로 유지
- **장점**: 동일 클러스터 소비자는 무변경; redis TLS 개조 불필요.
- **단점**: cache 가 메시/Lattice 데이터플레인 밖에 놓임 (동일 클러스터 한정이므로 수용).

### 옵션 3: 외부 공유 저장소(ElastiCache)로 이전
- **장점**: blue/green 의 cold cache 문제도 함께 해결.
- **단점**: 본 랩 범위 밖; 인프라 비용.

## 결정
동일 클러스터 트래픽은 옵션 2 (`bluegreen/02-cache.yaml.tpl` 에 기본 설계로 반영).
캐시 공유가 필요한 프로덕션에서는 옵션 3 을 권장 방향으로 한다.

## 영향

### 긍정적
- redis 에 TLS 를 강제로 켤 필요 없음; 단순하고 실측으로 안전성 확인됨.

### 부정적
- VPC 간/클러스터 간 캐시 접근에는 별도 해법 필요 (TLS 지원 redis 또는 ElastiCache).

## 참고 자료
- MIGRATION-GUIDE.md Phase 5 (TLS passthrough 실측과 대조 실험)
