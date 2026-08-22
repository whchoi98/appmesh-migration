# Security / 보안 구현 상세

[![English](https://img.shields.io/badge/Language-English-blue)](#english)
[![한국어](https://img.shields.io/badge/Language-한국어-red)](#korean)

<a id="english"></a>
## English

### 1. Overview
Identity and authorization for the migration: pod identity moves from mTLS certificate SANs
(App Mesh) to pod IAM roles (IRSA) with SigV4 request signing, enforced service-side by
Lattice IAMAuthPolicy. Transport encryption is provided by the Lattice-managed HTTPS listener
and optional Lattice→Pod re-encryption.

### 2. Components
| Component | Path | Purpose |
|---|---|---|
| Pod identity (blue) | `appmesh/create-irsa.sh` | IRSA for Envoy XDS access; same identity reused for SigV4 |
| Pod identity (green) | `bluegreen/create-green-irsa.sh` | Least-privilege IRSA (`vpc-lattice-svcs:Invoke` managed policy only) |
| Caller permission | `scripts/grant-lattice-invoke.sh` | Inline Invoke policy grant (dry-run by default) |
| Service-side authz | `lattice/04-iamauthpolicy.yaml.tpl`, `bluegreen/05`, `bluegreen/07` (backend-tls-auth) | authType NONE→AWS_IAM; Principal + SourceVpc condition |
| Request signing | sigv4-proxy sidecar (`bluegreen/04`, `lattice/03`, `sigv4-inject/`) | App-transparent SigV4 signing |
| Secret hygiene | `.gitignore`, `.claude/hooks/secret-scan.sh` | .env/rendered/logs excluded; staged-file secret scan |

### 3. Key Decisions
- mTLS → SigV4 + IAMAuthPolicy: caller IAM permission and service-side policy apply
  independently (defense in depth); measured unsigned 403 / caller 200 / other identity 403
- Known lab trade-offs (tighten before production): `LATTICE_INVOKE_RESOURCE="*"`,
  IAMAuthPolicy `Resource: "*"`, SG ingress `IpProtocol=-1`
- Never share a sigv4-proxy as a common egress proxy — it would merge signing identities
  and break per-service authorization

### 4. Code Pointers
- `bluegreen/05-iamauthpolicy.yaml.tpl` — Principal/Condition pattern (green)
- `scripts/grant-lattice-invoke.sh` — dry-run/apply pattern for IAM changes
- `sigv4-inject/check-injection.sh` — detects silently-uninjected pods (failurePolicy=Ignore trade-off)

### 5. Cross-references
- Related modules: `bluegreen/CLAUDE.md`, `sigv4-inject/CLAUDE.md`, `scripts/CLAUDE.md`
- Related ADRs: ADR-001 (identity model context)
- Related runbooks: `docs/runbooks/bluegreen-cutover.md`

<a id="korean"></a>
## 한국어

### 1. 개요
마이그레이션의 신원·인가 계층: Pod 신원이 mTLS 인증서 SAN(App Mesh)에서 Pod IAM Role(IRSA) +
SigV4 요청 서명으로 전환되고, 서비스 측에서는 Lattice IAMAuthPolicy 가 인가를 강제합니다.
전송 암호화는 Lattice 관리형 HTTPS 리스너와 선택적 Lattice→Pod 재암호화가 담당합니다.

### 2. 구성요소
| 구성요소 | 경로 | 목적 |
|---|---|---|
| Pod 신원 (blue) | `appmesh/create-irsa.sh` | Envoy XDS 접근용 IRSA; 동일 신원을 SigV4 에 재사용 |
| Pod 신원 (green) | `bluegreen/create-green-irsa.sh` | 최소권한 IRSA (`vpc-lattice-svcs:Invoke` 관리형 정책만) |
| 호출자 권한 | `scripts/grant-lattice-invoke.sh` | Invoke 인라인 정책 부여 (기본 dry-run) |
| 서비스 측 인가 | `lattice/04-iamauthpolicy.yaml.tpl`, `bluegreen/05`, `bluegreen/07`(backend-tls-auth) | authType NONE→AWS_IAM; Principal + SourceVpc 조건 |
| 요청 서명 | sigv4-proxy 사이드카 (`bluegreen/04`, `lattice/03`, `sigv4-inject/`) | 앱 무수정 SigV4 서명 |
| 시크릿 위생 | `.gitignore`, `.claude/hooks/secret-scan.sh` | .env/rendered/로그 제외; staged 파일 시크릿 스캔 |

### 3. 주요 결정
- mTLS → SigV4 + IAMAuthPolicy: 호출자 IAM 권한과 서비스 측 정책이 독립적으로 이중
  적용(defense in depth); 무서명 403 / 호출자 200 / 타 신원 403 실측
- 알려진 랩 트레이드오프 (프로덕션 전 축소): `LATTICE_INVOKE_RESOURCE="*"`,
  IAMAuthPolicy `Resource: "*"`, SG 인바운드 `IpProtocol=-1`
- sigv4-proxy 를 공용 egress 프록시로 합치지 말 것 — 서명 신원이 공유되어 서비스 단위
  인가가 깨짐

### 4. 코드 포인터
- `bluegreen/05-iamauthpolicy.yaml.tpl` — Principal/Condition 패턴 (green)
- `scripts/grant-lattice-invoke.sh` — IAM 변경의 dry-run/apply 패턴
- `sigv4-inject/check-injection.sh` — 조용한 주입 누락 탐지 (failurePolicy=Ignore 트레이드오프)

### 5. 상호 참조
- 관련 모듈: `bluegreen/CLAUDE.md`, `sigv4-inject/CLAUDE.md`, `scripts/CLAUDE.md`
- 관련 ADR: ADR-001 (신원 모델 맥락)
- 관련 런북: `docs/runbooks/bluegreen-cutover.md`
