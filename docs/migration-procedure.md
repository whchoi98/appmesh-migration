# App Mesh → VPC Lattice 마이그레이션 상세 절차서

> **문서 역할**: 단계별 절차의 원리·게이트·검증 방법을 상세히 설명하는 실행 문서.
> 빠른 명령 모음은 [README.md](../README.md), 실측 수치와 분석 근거는
> [MIGRATION-GUIDE.md](../MIGRATION-GUIDE.md), 요약 런북은
> [runbooks/bluegreen-cutover.md](runbooks/bluegreen-cutover.md)를 보세요.
>
> **검증 이력**: 전 절차를 실제 EKS 1.33 클러스터에서 **전체 사이클 2회**
> (원복 → 마이그레이션 → 300요청 무실패 실측 → 인증 → e2e TLS) 수행해 검증했습니다
> (2026-08-24). 문서의 모든 시간·코드·함정은 실측값입니다.

---

## 1. 개요

### 1.1 무엇을 옮기는가

| | AS-IS (blue) | TO-BE (green) |
|---|---|---|
| 서비스 메시 | AWS App Mesh (**EOL 2026-09-30**) | Amazon VPC Lattice |
| 데이터플레인 | Envoy 사이드카 (Pod마다 주입) | 관리형 (사이드카 없음) |
| 서비스 디스커버리 | Cloud Map DNS (`appmesh-test.local`) | Lattice 생성 도메인 (Host/SNI 기반) |
| 상호 인증 | mTLS (인증서 SAN = 신원) | SigV4 서명 + IAMAuthPolicy (Pod IAM Role = 신원) |
| 전송 암호화 | mTLS | Lattice 관리형 TLS (+선택: Lattice→Pod 재암호화) |
| 네임스페이스 | `demo` | `demo-green` |

### 1.2 리소스 개념 매핑

| App Mesh | VPC Lattice (Gateway API) |
|---|---|
| Mesh | Gateway (= Lattice Service Network) |
| VirtualService + VirtualRouter + Route | HTTPRoute (1 Route = 1 Lattice Service) |
| VirtualNode (+ Cloud Map) | Target Group (+ TargetGroupPolicy 헬스체크) |
| VirtualRouter weightedTargets | HTTPRoute backendRefs.weight |
| Envoy 사이드카 | 없음 (관리형 데이터플레인) |
| mTLS 인증서 SAN 신원 | Pod IAM Role (IRSA) + SigV4 + IAMAuthPolicy |
| TCP VirtualNode listener | TLSRoute(TLS passthrough)만 — **평문 TCP 전환 불가** |

### 1.3 전략: blue/green을 쓰는 이유 (ADR-001)

- **in-place 전환**: Cloud Map A 레코드 TTL(300s) 때문에 구 DNS 경로가 **4.5~5분 블랙홀**
  (실측). TTL 30s 하향 시에도 약 36초 실패.
- **blue/green**: `demo`를 끝까지 수정하지 않고(`demo-green`에 mesh 라벨을 붙이지 않아
  사이드카 주입·Cloud Map 등록이 원천 차단) 진입점만 전환 → **DNS stale 구간이 없음**.
  실측: 전환·롤백 통틀어 실패 0건 (1차 269요청, 재검증 300요청 × 2회).

이 문서는 blue/green 경로를 기준으로 하고, in-place는 부록 A에만 둡니다.

---

## 2. 사전 준비 (Phase 0)

### 2.1 도구·권한

```bash
bash scripts/setup.sh    # git/aws/kubectl/eksctl/helm/envsubst/openssl 확인 + .env 생성 + hooks
```

- 대상 클러스터 kubeconfig 접근, IAM 권한 (eksctl iamserviceaccount, iam put-role-policy,
  VPC Lattice 리소스는 컨트롤러 IRSA가 담당)

### 2.2 환경값과 렌더링 파이프라인

모든 매니페스트는 `*.yaml.tpl` 템플릿이며, 환경 의존값은 `.env` 한 곳에서 관리합니다.

```bash
cp .env.example .env && $EDITOR .env    # 계정/리전/VPC/서브넷/KMS
bash scripts/render.sh                  # → rendered/ 생성
```

`render.sh`의 안전장치 (이해하고 쓰면 디버깅이 빨라집니다):

1. **envsubst allowlist** — `.env`에 정의된 키만 치환. 매니페스트 안의 무관한 `$` 토큰
   (nginx 변수 등)은 건드리지 않음.
2. **3단 폴백** — 클러스터 생성 후에만 확정되는 값(IRSA Role ARN, Lattice 도메인)은
   `.env 값 → kubectl 자동 조회 → *_NOT_RESOLVED_YET 센티널` 순서로 해석.
   **센티널은 결함이 아니라 "선행 리소스가 아직 없다"는 정상 상태**입니다.
   apply 경로에서는 migrate.sh 의 가드가 센티널 유입을 차단합니다.
3. **미치환 `${VAR}` 검사** — 남아 있으면 즉시 실패 (배포 사고 방지).

### 2.3 재현 전제 조건 4건 (누락 시 원인 파악이 어려운 실패)

| # | 항목 | 누락 시 증상 |
|---|---|---|
| 1 | Gateway API CRD **experimental 채널** | Phase 5에서 `no matches for kind TLSRoute` |
| 2 | GatewayClass 수동 생성 (`lattice/00`) | Gateway가 PROGRAMMED 되지 않음 (Helm 차트가 안 만들어줌) |
| 3 | Pod별 IRSA 선행 생성 | Envoy가 Unauthorized로 영구 NotReady |
| 4 | Lattice prefix list(IPv4+**IPv6**) SG 허용 | Lattice→Pod 전 트래픽 타임아웃 |

### 2.4 프라이빗 서브넷 환경 필수 체크

인터페이스 VPC 엔드포인트 + 이그레스 방화벽 구조에서는 **신규 클러스터 SG를 엔드포인트
SG에 443 허용하지 않으면 노드 부트스트랩이 실패**합니다 (nodeadm의 EC2 DescribeInstances
타임아웃, 실측). 클러스터 생성 직후 README "사전 체크" 절의 명령을 수행하세요.

---

## 3. Phase 1 — AS-IS 구축과 기준선

```bash
eksctl create cluster -f rendered/cluster.yaml
bash appmesh/install-controller.sh     # 컨트롤러 + Cloud Map NS (전파 1~2분 대기)
bash appmesh/create-irsa.sh            # Envoy XDS 접근용 — SigV4 신원으로 재사용됨
bash scripts/render.sh                 # IRSA ARN 반영
kubectl apply -f rendered/appmesh/     # 00 → 03 순서
```

**기준선을 반드시 기록**하세요 — 전환 후 비교의 근거입니다:

```bash
kubectl -n demo get pods    # 전부 2/2 (app + envoy)
kubectl -n demo exec deploy/frontend -c app -- curl -s -o /dev/null -w '%{http_code}\n' \
  http://backend.appmesh-test.local/                                    # → 200
```

---

## 4. Phase 2 — Lattice 준비 (무중단)

```bash
bash lattice/install-controller.sh                       # CRD + 컨트롤러 + SG prefix list
kubectl apply -f rendered/lattice/00-gatewayclass.yaml
kubectl apply -f rendered/lattice/01-gateway.yaml
```

`01-gateway.yaml`이 **Gateway의 유일한 정의**입니다 (리스너: `http:80` 검증용 /
`https:443` Terminate — **ACM 불필요**, Lattice 관리형 인증서 / `tls:8443` Passthrough).
라우트 파일들은 parentRefs로 참조만 하므로 재적용 순서에 리스너가 소실되지 않습니다.

⚠ **리스너 포트는 사실상 불변** — 바꾸면 HTTPRoute의 parentRef를 떼었다 다시 붙여야
Lattice 리스너가 재생성됩니다 (실측). 포트 설계를 먼저 확정하세요.

---

## 5. Phase 3-BG — 전환 (핵심)

### 5.1 자동화 경로 (권장)

```bash
bash scripts/migrate.sh                       # 계획 — 완료/대기 단계 감지 (변경 없음)
bash scripts/migration-dashboard.sh --watch   # 별도 터미널: 실시간 관찰
bash scripts/migrate.sh --apply               # 1~8단계 실행
```

`migrate.sh`의 단계와 내장 게이트 — **각 단계는 클러스터 상태에서 완료를 감지하므로
중단 후 재실행하면 완료 단계는 SKIP 됩니다** (멱등 재개, 실측 검증):

| 단계 | 하는 일 | 내장 게이트/검증 |
|---|---|---|
| 1 precheck | 전제 조건 점검 | 클러스터 접근, 컨트롤러 설치 여부 |
| 2 render | 렌더링 | 미치환 변수 검사 |
| 3 irsa | green frontend IRSA | `vpc-lattice-svcs:Invoke` 관리형 정책만 (최소권한) |
| 4 stack | Gateway + green 00~03 적용 | Gateway PROGRAMMED 대기 → Route 도메인 할당 대기(≤300s) |
| 5 frontend | 재렌더링 → 04 배포 | **플레이스홀더 가드** + `--host` 도메인 일치 검사 |
| 6 verify | green 단독 검증 | **≤120s 폴링** (프로비저닝 창 §8.1) + blue 무영향 200 |
| 7 edge | 진입점 하네스 배포 | 재적용으로 전환 상태가 초기화되면 자동 재전환 |
| 8 switch | blue → green 전환 | green 사전 200 → **seed 도메인 동기화 대기** → 전환 → **upstream 색상 재검증**(200은 blue도 반환하므로) → 실패 시 **blue 자동 복귀** |

실측 소요: 3~8단계 전체 약 2.5분 (IRSA CloudFormation ~1분 포함).

### 5.2 수동 경로 (원리 이해용)

자동화가 하는 일과 동일합니다 — README Phase 3-BG의 1~5단계 명령과 같으며, 핵심 순서
의존성은 다음 하나입니다: **③ Route 적용 → 도메인 할당 → 재렌더링 → ④ frontend 적용**.
(green frontend의 sigv4-proxy `--host`에 Lattice 도메인이 배포 스펙으로 박히기 때문)

### 5.3 무중단 실측

```bash
# 터미널 A — 300회 × 0.2s (약 60초), 실패 시 exit 1
bash scripts/measure-cutover.sh 300 0.2

# 터미널 B — 측정 창 안에서 전환/롤백
bash bluegreen/switch-edge.sh blue
sleep 10
bash bluegreen/switch-edge.sh green
```

해석: `300 200 / 실패 0건`이면 무중단. 실패가 있으면 **실패 인덱스**(#N → 코드)가
출력되므로 전환 시각과 대조해 원인 구간을 특정할 수 있습니다.
⚠ IAMAuthPolicy 적용 상태에서는 green 구간이 403으로 집계됩니다 — 순수 무중단 측정은
**인증 적용 전에** 수행하세요 (스크립트가 시작 시 경고).

### 5.4 즉시 롤백 (언제든)

```bash
bash bluegreen/switch-edge.sh blue    # 무손실 — blue/green 이 동시에 살아있는 것이 전제
```

edge 전환 상태는 pod의 emptyDir에만 존재합니다 — **pod 재시작 시 blue로 복귀**
(하네스의 의도된 한계; 실환경에서는 ALB 타깃그룹/Route 53이 이 역할).

---

## 6. Phase 4 — 인증 (mTLS 대체)

```bash
bash scripts/migrate.sh --apply --with-auth
```

내부 동작과 검증 (모두 자동):

1. `05-iamauthpolicy` 적용 → Lattice authType `NONE → AWS_IAM` (컨트롤러 비동기 반영)
2. **무서명 직접 호출이 403이 될 때까지 폴링(≤180s)** — apply 직후 검증하면 반영 전
   상태를 측정하는 레이스가 있어 반드시 수렴을 기다립니다
3. 서명 경로(green frontend) 200 확인
4. edge(무서명) 403 수렴 확인(≤60s) — **반영은 경로/커넥션별로 지연**됩니다 (실측:
   직접 호출 403 수렴 후에도 edge는 수십 초간 200 → 이후 403)

결과 3종이 mTLS SAN 검증과 동등한 서비스 단위 인가입니다:
**무서명 403 / 호출자 신원 200 / 타 신원 403** (호출자 IAM 권한과 서비스 측 정책이
독립적으로 이중 적용 — defense in depth).

⚠ edge 하네스는 서명하지 않으므로 인증 적용 후 403이 **정상**입니다. 실환경에서는
진입점이 웹 계층(서명 주체)을 호출하므로 해당 없음.

선택 — 사이드카 자동 주입(서비스가 많을 때): `bash sigv4-inject/install-controller.sh`
+ 네임스페이스 라벨. 주입 포트는 **:8005 하드코딩**(수동 방식 8080과 다름), 배포 후
`bash sigv4-inject/check-injection.sh`로 주입 누락 탐지 필수 (failurePolicy=Ignore의 대가).

---

## 7. Phase 4.5 — end-to-end 암호화 (선택)

```bash
bash scripts/migrate.sh --apply --with-tls
```

내부 동작: 자체 서명 인증서 Secret 생성(`create-backend-tls-cert.sh`, 멱등) → 07 적용
(TLS 종료 nginx + https 전용 HTTPRoute + TargetGroupPolicy + 전용 IAMAuthPolicy) →
Route 도메인 대기 → 재렌더링 → 검증 클라이언트 200 폴링(≤120s).

구간별 암호화: 클라이언트→Lattice는 관리형 인증서(https:443), Lattice→Pod는
TargetGroupPolicy 재암호화. **함정**: `protocol: HTTPS`만 쓰고
`healthCheck.protocol: HTTPS`를 빼면 헬스체크가 평문으로 나가 타겟이 **영구 UNHEALTHY**
(실측 — 07에는 반영되어 있음). Lattice는 백엔드 인증서를 검증하지 않으므로 자체 서명으로
충분합니다 (단, 암호화만 제공 — 백엔드 신원 검증은 아님).

---

## 8. 실측 지식 카탈로그 (함정 → 원인 → 대처)

### 8.1 Lattice 신규 서비스의 프로비저닝 창 (~1분, 실측 2026-08-24)

| 순서 | 증상 | 의미 |
|---|---|---|
| 1 | `connection reset` / 502 | 리스너 미준비 |
| 2 | 404 | Host 등록이 공유 데이터플레인에 미전파 |
| 3 | 200 | 준비 완료 |

**교훈: 생성 직후의 단발 검증은 검증이 아닙니다.** migrate.sh의 모든 검증이 이 창을
폴링으로 통과합니다. 수동 검증 시에도 1분은 재시도하세요.

### 8.2 그 외 주요 함정

| 함정 | 증상 | 대처 |
|---|---|---|
| IAMAuthPolicy 경로별 반영 지연 | 직접 호출 403인데 edge는 수십 초 200 | 관심 경로의 수렴을 폴링 |
| sigv4-proxy 스킴 불일치 | 서명은 성공하는데 502 | `--upstream-url-scheme`을 리스너와 일치 (`.env`의 SIGV4_UPSTREAM_SCHEME) |
| Route 재생성 → 도메인 변경 | frontend가 죽은 도메인 호출 | 재렌더링+재배포 (migrate.sh 자동; 대시보드가 스테일 경고) |
| nginx HTTP/1.0 프록시 | Envoy 426 Upgrade Required | `proxy_http_version 1.1` |
| Lattice IPv6 응답 | `Network is unreachable` | resolver `ipv6=off` + IPv6 prefix list도 SG 허용 |
| TLS passthrough SNI 불일치 | curl exit 35 | 클라이언트 SNI = TLSRoute hostnames |
| 미등록 Host 호출 | 404 | Host/SNI를 Lattice 도메인으로 (edge가 재작성) |
| 200으로 전환 성공 판정 | blue도 200이라 오판 | **upstream 색상**을 검증 (migrate.sh run_8) |

---

## 9. 원복 (전체 철거)

```bash
bash scripts/rollback.sh              # 계획 (변경 없음)
bash scripts/rollback.sh --apply      # 확인 프롬프트 후 철거 (--yes 로 생략 가능)
```

철거 순서(의존성 역순)와 게이트 — 실측 소요 약 75~90초:

1. **진입점 blue 복귀** — demo 경유 + **edge 경유 실측 200** 게이트를 통과해야
   비가역 지점으로 진행 (blue 비정상이면 중단, `--force`로만 강행)
2. IAMAuthPolicy 삭제 → 유한 대기
3. HTTPRoute 삭제 → 컨트롤러의 Lattice Service/TG 정리를 유한 대기
   (`--wait=false` + `kubectl wait` 분리 — finalizer 무한 대기 방지)
4. `bg-edge` / `demo-green` 네임스페이스 삭제
5. green IRSA(CloudFormation 스택) 삭제 (`--keep-irsa`로 유지 가능; 관리형 정책은 재사용 위해 보존)
6. 재렌더링 — green 값이 센티널로 돌아가는 것은 **정상**

⚠ **HTTPRoute를 삭제하면 재생성 시 Lattice 도메인이 바뀝니다** — 재전환 시 migrate.sh의
재렌더링이 자동 반영하므로 별도 조치는 불필요합니다.

---

## 10. Phase 6 — blue 정리 (안정화 후)

```bash
kubectl delete -f rendered/appmesh/03-frontend.yaml -f rendered/appmesh/02-cache-tcp.yaml \
  -f rendered/appmesh/01-backend-http.yaml -f rendered/appmesh/00-mesh.yaml
helm -n appmesh-system uninstall appmesh-controller
# Cloud Map 네임스페이스/서비스 정리
```

이후에는 즉시 롤백 대상(blue)이 없으므로, 이 단계는 green 안정화 기간을 충분히 가진 뒤
수행합니다. Phase 6 이후 측정은 `measure-cutover.sh --from demo-green/frontend`.

---

## 11. TCP 서비스 (cache) — 전환하지 않는 이유 (ADR-002)

평문 TCP(redis:6379)는 Lattice로 옮길 수 없습니다 (실측 확정):
TLS passthrough는 SNI 기반 + **백엔드가 TLS를 말해야 함** + TCP 헬스체크 미지원 +
passthrough에 IAMAuthPolicy 불가. → **green의 cache는 ClusterIP 유지**가 기본 설계이며
blue/green 경로에는 이미 반영되어 있습니다. 캐시를 클러스터 간 공유해야 하면
ElastiCache 등 외부 분리가 방향입니다 (green redis는 빈 캐시로 시작 — cold cache 유의).

---

## 12. 검증 체크리스트

전환 완료 판정 (대시보드 `bash scripts/migration-dashboard.sh`가 자동 추론):

- [ ] Gateway PROGRAMMED=True, 리스너 3개 (80/443/8443)
- [ ] 트래픽 경로 GREEN · ACTIVE (upstream 색상 기준 — 200 아님)
- [ ] 무중단 실측: `measure-cutover.sh` 실패 0건 (인증 적용 전 측정분)
- [ ] 인가 3종: 무서명 403 / 서명 200 / 타 신원 403
- [ ] (선택) e2e: backend-tls-client 200
- [ ] blue 경로 여전히 200 (롤백 안전성 — Phase 6 전까지)
- [ ] 대시보드에 스테일 `--host` 경고 없음

---

## 부록 A — in-place 전환 (blue/green 불가한 경우만)

**전환 전** Cloud Map DNS TTL 하향(300s→30s)이 필수이고, TTL 변경 후 구 캐시가 만료될
만큼 기다린 뒤 전환해야 합니다. 그래도 약 36초의 실패 창이 남습니다 (TTL 300s 그대로면
4.5~5분). 절차는 README "Phase 3 — 전환 (in-place)" 참조. `lattice/03-frontend-sigv4.yaml.tpl`
이 이 경로 전용 템플릿이며, blue/green 설계에서는 적용하지 않습니다.

## 부록 B — 도구 요약

| 도구 | 용도 | 안전 특성 |
|---|---|---|
| `scripts/migrate.sh` | 1~8단계(+auth/tls) 오케스트레이션 | dry-run 기본, 멱등 SKIP, 게이트+자동 blue 복귀 |
| `scripts/rollback.sh` | 전체 원복 | dry-run 기본, fail-closed 게이트, 유한 대기 |
| `bluegreen/switch-edge.sh` | 즉시 전환/롤백 | Running·비종료 pod 전체 전환 |
| `scripts/measure-cutover.sh` | 무중단 실측 | 읽기 전용, 실패 인덱스 보고, 실패 시 exit 1 |
| `scripts/migration-dashboard.sh` | 상태 시각화 | 읽기 전용, 인증 상태·스테일 감지 |
| `sigv4-inject/check-injection.sh` | 주입 누락 탐지 | 읽기 전용, 누락 시 exit 1 |
