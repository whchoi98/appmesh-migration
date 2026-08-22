# App Mesh → VPC Lattice 마이그레이션 테스트 환경

모든 환경 의존값(계정/리전/VPC/서브넷/KMS/역할 ARN/이름)은 `.env` 에서 주입됩니다.
매니페스트는 `*.yaml.tpl` 템플릿이며 `scripts/render.sh` 가 `rendered/` 로 렌더링합니다.

## 구성 개요

- 클러스터: `${CLUSTER_NAME}` (EKS 1.33, eksctl) — 노드/Pod 전부 프라이빗 서브넷
- AS-IS: App Mesh (Envoy 사이드카) + Cloud Map(`${CLOUDMAP_NAMESPACE}`)
  - `frontend` → `backend` (HTTP:80, nginx)
  - `frontend` → `cache` (TCP:6379, redis)
- TO-BE: VPC Lattice (Gateway API Controller) + IAM SigV4 인증
  - 리스너: `http:80`(검증용) / **`https:443`(mTLS 전송 암호화 대체, ACM 불필요)** / `tls:8443`(Phase 5 실험)

검증 완료 환경: 계정 `061525506239` / `ap-northeast-2` / `vpc-0151a6dcd10c1c738` (lab-dmzvpc)
실측 결과와 상세 분석은 `MIGRATION-GUIDE.md` 를 보세요.

## 전제 조건 (누락 시 재현 불가)

| # | 항목 | 이유 |
|---|---|---|
| 1 | Gateway API CRD 는 **experimental 채널** | `standard` 에는 `TLSRoute` 가 없어 Phase 5 가 `no matches for kind TLSRoute` 로 실패합니다. `.env` 의 `GATEWAY_API_CHANNEL` |
| 2 | `GatewayClass` 수동 생성 | Helm 차트가 만들어주지 않습니다. 누락 시 Gateway 가 `PROGRAMMED` 되지 않고 원인 파악이 어렵습니다 |
| 3 | `tlsbackend-cert` Secret 선행 생성 | Phase 5 대조군 Pod 가 이 Secret 없이는 기동하지 않습니다. 생성 명령은 `lattice/06-*.yaml.tpl` 헤더 |
| 4 | Pod별 IRSA 선행 생성 | Envoy XDS 접근과 SigV4 신원에 모두 필요합니다. `04-iamauthpolicy` 의 Principal 은 `demo/frontend` SA 의 역할 ARN 이며 `render.sh` 가 자동 조회합니다 |

확인 명령:

```bash
kubectl get crd tlsroutes.gateway.networking.k8s.io \
  -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/channel}'   # → experimental
kubectl get gatewayclass
kubectl -n demo get secret tlsbackend-cert
kubectl -n demo get sa frontend -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}'
```

## 파일 구성

```
Appmesh-migration/
├── .env.example                       # 환경값 템플릿 (커밋 대상)
├── .env                               # 실제 값 (gitignore)
├── scripts/
│   ├── env.sh                         # .env 로딩 + 필수값 검증
│   ├── render.sh                      # *.yaml.tpl → rendered/
│   ├── grant-lattice-invoke.sh        # Phase 4 선행 IAM 권한 (기본 dry-run)
│   ├── migrate.sh                     # Phase 3-BG 오케스트레이션 (기본 dry-run)
│   ├── rollback.sh                    # 원복 — green 전체 철거 (기본 dry-run)
│   └── migration-dashboard.sh         # 전환 상태 시각화 (읽기 전용)
├── cluster.yaml.tpl                   # eksctl (프라이빗 노드)
├── appmesh/                           # AS-IS
│   ├── install-controller.sh          # 컨트롤러 + Cloud Map NS
│   ├── create-irsa.sh                 # 데모 앱 Pod별 IRSA
│   ├── 00-mesh.yaml.tpl
│   ├── 01-backend-http.yaml.tpl       # HTTP + Cloud Map
│   ├── 02-cache-tcp.yaml.tpl          # TCP + Cloud Map
│   └── 03-frontend.yaml.tpl
├── lattice/                           # TO-BE — 번호 = 적용 순서
│   ├── install-controller.sh          # Gateway API Controller + SG 허용
│   ├── 00-gatewayclass.yaml.tpl       # 차트가 안 만들어줌 — 필수
│   ├── 01-gateway.yaml.tpl            # Gateway 단일 정의 (http + tls 리스너)
│   ├── 02-backend-route.yaml.tpl      # HTTPRoute + TargetGroupPolicy
│   ├── 03-frontend-sigv4.yaml.tpl     # Phase 3 — sigv4-proxy 사이드카
│   ├── 04-iamauthpolicy.yaml.tpl      # Phase 4 — mTLS 대체 인가
│   ├── 05-cache-tlsroute.yaml.tpl     # Phase 5 — TCP 전환 시도 (TLSRoute)
│   └── 06-tls-passthrough-control.yaml.tpl  # Phase 5 대조군
├── bluegreen/                         # blue/green 전환 (권장 방식)
│   ├── create-green-irsa.sh           # green frontend IRSA + Invoke 관리형 정책
│   ├── switch-edge.sh                 # 진입점 blue ↔ green 전환
│   ├── 00-namespace.yaml.tpl          # green ns — Mesh 라벨 없음(사이드카 미주입)
│   ├── 01-backend.yaml.tpl            # 사이드카 없는 backend
│   ├── 02-cache.yaml.tpl              # ClusterIP redis (Lattice 미사용)
│   ├── 03-backend-route.yaml.tpl      # green HTTPRoute + TargetGroupPolicy
│   ├── 04-frontend.yaml.tpl           # sigv4-proxy, 엔드포인트를 스펙에 고정
│   ├── 05-iamauthpolicy.yaml.tpl      # green 전용 인가
│   ├── 06-edge.yaml.tpl               # 진입점 시뮬레이터 (테스트 하네스)
│   ├── 07-backend-tls.yaml.tpl        # Lattice→Pod 재암호화 + 검증 클라이언트
│   └── create-backend-tls-cert.sh     # 재암호화용 자체 서명 인증서 Secret
├── sigv4-inject/                      # sigv4-proxy 사이드카 자동 주입 (선택)
│   ├── install-controller.sh          # 어드미션 컨트롤러 + 웹훅 안전장치(검증 포함)
│   ├── check-injection.sh             # 주입 누락 탐지 (failurePolicy=Ignore 대비)
│   └── frontend-autoinject.yaml.tpl   # 어노테이션 기반 주입 예시
├── rendered/                          # 생성물 (gitignore, 항상 재생성 가능)
├── README.md                          # 본 문서 (실행 런북)
└── MIGRATION-GUIDE.md                 # 실측 기반 마이그레이션 가이드
```

`Gateway` 는 `01-gateway.yaml.tpl` 에서만 정의됩니다. 라우트 파일은 `parentRefs` 로 참조만
하므로, 어떤 순서로 재적용해도 리스너가 사라지지 않습니다.

## Phase 0 — 환경 설정

```bash
cp .env.example .env
$EDITOR .env            # 계정/리전/VPC/서브넷/KMS 채우기
bash scripts/render.sh  # rendered/ 생성 + 미치환 변수 검사
```

`render.sh` 는 다음을 강제합니다.

- `.env` 형식 검사, 필수값 누락 검사
- `SECRETS_KMS_KEY_ARN` 의 계정·리전이 `AWS_ACCOUNT_ID`/`AWS_REGION` 과 일치하는지 확인
- 렌더링 결과에 `${...}` 가 남으면 실패
- `FRONTEND_IAM_ROLE_ARN` 이 비어 있으면 `demo/frontend` SA 어노테이션에서 자동 조회

다른 환경을 병행하려면 `ENV_FILE` 로 분리합니다.

```bash
ENV_FILE=.env.stage bash scripts/render.sh
```

### 프라이빗 서브넷 환경 사전 체크 (lab-dmzvpc 계열 필수)

GWLB 이그레스 방화벽 + 인터페이스 VPC 엔드포인트 구조에서는 **신규 클러스터 SG가
엔드포인트 SG에 허용되지 않아 노드 부트스트랩이 실패**합니다(nodeadm 의 EC2
DescribeInstances 타임아웃). 클러스터 생성 후 즉시 다음을 수행하고 실패 인스턴스를 교체하세요.

```bash
# ec2 / sts / ecr.api / ecr.dkr / logs 등 엔드포인트 SG에 클러스터 SG 443 허용
aws ec2 authorize-security-group-ingress --group-id <endpoint-sg> \
  --ip-permissions "IpProtocol=tcp,FromPort=443,ToPort=443,UserIdGroupPairs=[{GroupId=<cluster-sg>}]"
```

실측 대상 엔드포인트 SG: `sg-03f2c38c475fec458`, `sg-01304a1d3a71721d1`,
`sg-04076f36efbac5796`, `sg-06b295c6318742745`

## Phase 1 — AS-IS (App Mesh)

```bash
eksctl create cluster -f rendered/cluster.yaml
bash appmesh/install-controller.sh     # 컨트롤러 + Cloud Map NS
bash appmesh/create-irsa.sh            # Pod별 IRSA (Envoy XDS 접근에 필수)

bash scripts/render.sh                 # IRSA 생성 후 재렌더링 (role ARN 반영)
kubectl apply -f rendered/appmesh/00-mesh.yaml
kubectl apply -f rendered/appmesh/01-backend-http.yaml
kubectl apply -f rendered/appmesh/02-cache-tcp.yaml
kubectl apply -f rendered/appmesh/03-frontend.yaml
```

기준선 검증 (전환 전 수치를 반드시 남길 것):

```bash
kubectl -n demo get pods    # 전부 2/2 (app + envoy)
kubectl -n demo exec deploy/frontend -c app -- curl -s http://backend.appmesh-test.local/   # 200
kubectl -n demo exec deploy/frontend -c app -- \
  bash -c 'exec 3<>/dev/tcp/cache.appmesh-test.local/6379; printf "PING\r\n" >&3; head -c 7 <&3'  # +PONG
```

## Phase 2 — TO-BE 준비 (Lattice, 서비스 무중단)

```bash
bash lattice/install-controller.sh                       # CRD(experimental) + 컨트롤러 + SG
kubectl apply -f rendered/lattice/00-gatewayclass.yaml   # 차트가 만들지 않음 — 필수
kubectl apply -f rendered/lattice/01-gateway.yaml
kubectl apply -f rendered/lattice/02-backend-route.yaml
# → Lattice Service/Target Group 생성. App Mesh와 병행 운영 상태 (양 경로 모두 200)
```

## Phase 3-BG — 전환 (blue/green, 권장)

in-place 대신 blue 옆에 green 스택을 세우고 진입점만 옮깁니다.
**실측: 전환·롤백 269 요청 중 실패 0건** (MIGRATION-GUIDE 부록 C).
`demo` 는 끝까지 손대지 않으므로 DNS stale 구간이 발생하지 않습니다.

아래 1~7단계는 스크립트로 오케스트레이션할 수 있습니다. 각 단계는 클러스터 상태에서
완료 여부를 감지하므로 중단 후 재실행해도 안전하고, `NOT_RESOLVED_YET` 플레이스홀더가
남은 산출물은 apply 전에 차단됩니다.

```bash
bash scripts/migrate.sh                      # 계획 출력 — 완료/대기 단계 감지 (변경 없음)
bash scripts/migrate.sh --apply              # 실행 (--with-auth / --with-tls 선택)
bash scripts/migration-dashboard.sh --watch  # 전환 상태 실시간 시각화 (읽기 전용)
bash scripts/rollback.sh                     # 원복 계획 (--apply 시 green 전체 철거)
```

```bash
# 1. green IRSA (Invoke 관리형 정책 포함)
bash bluegreen/create-green-irsa.sh

# 2. Gateway + green 스택
kubectl apply -f rendered/lattice/00-gatewayclass.yaml
kubectl apply -f rendered/lattice/01-gateway.yaml
kubectl apply -f rendered/bluegreen/00-namespace.yaml
kubectl apply -f rendered/bluegreen/01-backend.yaml
kubectl apply -f rendered/bluegreen/02-cache.yaml
kubectl apply -f rendered/bluegreen/03-backend-route.yaml

# 3. Route 가 프로그램되면 재렌더링 → green 엔드포인트가 frontend 스펙에 주입됨
bash scripts/render.sh
kubectl apply -f rendered/bluegreen/04-frontend.yaml

# 4. green 단독 검증 (blue 무영향)
#    sigv4-proxy 의 --host 가 대상을 들고 있으므로 앱은 Host 헤더가 필요 없습니다
kubectl -n demo-green exec deploy/frontend -c app -- \
  curl -s -o /dev/null -w '%{http_code}\n' $BACKEND_URL/
kubectl -n demo exec deploy/frontend -c app -- curl -s -o /dev/null -w '%{http_code}\n' \
  http://backend.appmesh-test.local/          # blue 는 계속 200

# 5. 진입점 전환 (실제로는 ALB 타깃그룹 / Route 53 레코드)
kubectl apply -f rendered/bluegreen/06-edge.yaml     # 테스트 하네스
bash bluegreen/switch-edge.sh green
bash bluegreen/switch-edge.sh blue                   # 롤백 — 즉시

# 6. green 인증 강제
kubectl apply -f rendered/bluegreen/05-iamauthpolicy.yaml

# 7. (mTLS 를 쓰고 있었다면) Lattice→Pod 구간까지 암호화 = end-to-end 암호화
bash bluegreen/create-backend-tls-cert.sh        # 자체 서명 인증서 Secret 생성
kubectl apply -f rendered/bluegreen/07-backend-tls.yaml
bash scripts/render.sh                           # 라우트 도메인 자동 반영
kubectl apply -f rendered/bluegreen/07-backend-tls.yaml   # 검증 클라이언트 갱신
kubectl -n demo-green exec deploy/backend-tls-client -c app -- \
  curl -s -w ' %{http_code}\n' $BACKEND_TLS_URL/          # → backend-tls-ok 200

# 8. 안정화 후 blue 제거 (Phase 6)
```

주의점:

- green 네임스페이스에는 `mesh: ${MESH_NAME}` 라벨을 **붙이지 않습니다.** 그래야 사이드카
  주입과 Cloud Map 등록이 일어나지 않고 blue 와 완전히 분리됩니다
- `cache`(평문 TCP)는 green 안에서 ClusterIP 로 둡니다. Lattice 에 올릴 필요가 없습니다
- green 의 redis 는 **캐시가 비어 있습니다.** cold cache 부하를 감안하거나 캐시를 외부로 분리
- 진입점을 새로 붙일 때 `proxy_http_version 1.1` 확인. HTTP/1.0 으로 App Mesh 백엔드에
  프록시하면 Envoy 가 **426 Upgrade Required** 를 반환합니다
- 호출 측 코드를 바꾸지 않고 별칭 이름의 CNAME 만 옮기려면 그 이름을 Lattice **커스텀 도메인**
  으로 등록해야 합니다(생성 시 고정). 미등록 이름으로 호출하면 **404** 입니다.
  엣지가 Host 를 재작성할 수 있으면 불필요합니다

## Phase 3 — 전환 (in-place, blue/green 불가한 경우)

> 전환 **전에** Cloud Map DNS TTL 을 하향하세요(300s → `CLOUDMAP_DNS_TTL`).
> 실측: TTL 300s 이면 구 경로가 **4.5~5분**, TTL 30s 로 낮추면 **약 36초** 실패합니다
> (MIGRATION-GUIDE §3-2, §3-2-1). TTL 변경 후 구 캐시가 만료될 만큼(≈기존 TTL) 기다린
> 뒤 전환해야 효과가 납니다. blue/green 이 가능하면 그쪽을 택하세요.
>
> ```bash
> aws servicediscovery update-service --id <service-id> \
>   --service '{"DnsConfig":{"DnsRecords":[{"Type":"A","TTL":30}]}}'
> ```

```bash
# 1. 사이드카 주입 중지
kubectl label ns demo appmesh.k8s.aws/sidecarInjectorWebhook=disabled --overwrite
# 2. frontend를 SigV4 프록시 버전으로 교체
kubectl apply -f rendered/lattice/03-frontend-sigv4.yaml
# 3. backend 롤링 재기동 → Envoy 제거
kubectl -n demo rollout restart deploy/backend
# 4. Lattice DNS로 호출 검증 (인증 정책 적용 전)
kubectl -n demo exec deploy/frontend -c app -- \
  curl -s $(kubectl -n demo get httproute backend \
    -o jsonpath='{.metadata.annotations.application-networking\.k8s\.aws/lattice-assigned-domain-name}')
```

## Phase 4 — mTLS 대체: IAM 인증 강제

```bash
bash scripts/grant-lattice-invoke.sh            # 계획 확인 (IAM 변경 없음)
bash scripts/grant-lattice-invoke.sh --apply    # frontend 역할에 Invoke 권한 부여

kubectl apply -f rendered/lattice/04-iamauthpolicy.yaml
# 서명 없는 요청 → 403, sigv4-proxy 경유 → 200, 타 서비스 신원 → 403 확인
```

### sigv4-proxy 사이드카 자동 주입 (선택)

서비스가 많아 Deployment 마다 사이드카 블록을 넣는 것이 부담이면 어드미션 컨트롤러로
어노테이션 기반 주입을 씁니다. 수동 방식과의 비교·실측은 MIGRATION-GUIDE 부록 D 입니다.

```bash
bash sigv4-inject/install-controller.sh                       # 컨트롤러 + 웹훅 안전장치
kubectl label ns demo-green sigv4-proxy-injection=enabled --overwrite
kubectl apply -f rendered/sigv4-inject/frontend-autoinject.yaml

kubectl -n demo-green get pod -l app=frontend-autoinject \
  -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.name} {end}{"\n"}{end}'   # app sidecar-aws-sigv4-proxy
```

주의점:

- 주입되는 프록시는 **:8005** 에서 듣습니다(컨트롤러 소스 하드코딩). 수동 템플릿의 8080 과
  규약이 다르므로 혼용 시 앱 설정이 갈립니다
- 차트 기본 컨트롤러 이미지(`1.0`)는 `upstream-url-scheme` / `unsigned-payload`
  어노테이션을 **무시**합니다. Lattice HTTP:80 에서는 502 가 되므로 `.env` 의
  `SIGV4_INJECT_CONTROLLER_IMAGE`(digest 고정) 를 씁니다
- 차트가 만드는 웹훅은 `failurePolicy` 미지정(=`Fail`) + 스코프 무제한입니다.
  설치 스크립트가 `failurePolicy: Ignore` 와 `namespaceSelector` 를 넣어 보정합니다
- Pod 단위 신원은 유지됩니다(다른 신원 403 실측 확인). 인가 모델은 수동 방식과 동일합니다
- `failurePolicy: Ignore` 의 대가로 **컨트롤러가 죽은 동안 만들어진 Pod 는 사이드카 없이
  조용히 Ready** 가 됩니다(실측). 반드시 주입 누락을 탐지하세요
  ```bash
  bash sigv4-inject/check-injection.sh          # 누락 있으면 exit 1
  ```

## Phase 5 — TCP 서비스 검증 (결론: 평문 TCP 는 전환 불가)

```bash
kubectl apply -f rendered/lattice/05-cache-tlsroute.yaml

# 대조군 — TLS를 직접 종료하는 백엔드. Secret 을 먼저 만들어야 Pod 가 기동합니다
# (openssl 명령은 lattice/06-tls-passthrough-control.yaml.tpl 헤더 주석에 있음)
kubectl -n demo create secret tls tlsbackend-cert --cert=/tmp/tls.crt --key=/tmp/tls.key
kubectl apply -f rendered/lattice/06-tls-passthrough-control.yaml
```

## Phase 6 — 정리

```bash
kubectl delete -f rendered/appmesh/03-frontend.yaml -f rendered/appmesh/02-cache-tcp.yaml \
  -f rendered/appmesh/01-backend-http.yaml -f rendered/appmesh/00-mesh.yaml
helm -n appmesh-system uninstall appmesh-controller
# Cloud Map 네임스페이스/서비스도 함께 정리
```

## 주의사항

- **App Mesh EOL: 2026-09-30.** 커스텀 도메인을 쓰는 경우에만 ACM 준비 리드타임을 역산할 것.
  Lattice 생성 도메인으로 가면 리드타임 항목이 없습니다
- HTTPS(Terminate) 리스너는 **ACM 인증서 없이도** 만들 수 있습니다. `certificateRefs` 는
  Gateway API 스펙 요건일 뿐이라 더미 값(`name: unused`)을 넣으면 되고, Lattice 가
  자기 생성 FQDN 에 관리형 인증서를 자동 발급합니다. **커스텀 도메인을 쓸 때만** ACM 필요
- Gateway 리스너 **포트를 바꿔도 이미 만들어진 Lattice 리스너는 갱신되지 않습니다.**
  HTTPRoute 의 해당 `parentRef` 를 떼고 다시 붙여야 재생성됩니다. 포트 설계를 먼저 확정할 것
- `sigv4-proxy` 의 `--upstream-url-scheme` 은 **Gateway 리스너와 일치**해야 합니다.
  `https` 리스너에 `http` 로 보내거나 그 반대면 서명은 성공하고 프록시에서 502 가 납니다.
  HTTPS 를 443 에 두면 `--host` 에 포트를 붙일 필요가 없고 `--sign-host` 도 불필요합니다
- `sigv4-proxy` 에 `--host` 로 대상을 고정하면 **앱은 베이스 URL만 바꾸면 됩니다**
  (`http://localhost:8080`). 서명·자격증명은 코드에 등장하지 않습니다.
  서비스가 많으면 `aws-observability/aws-sigv4-proxy-admission-controller` 로 사이드카 주입을
  자동화할 수 있습니다(App Mesh 인젝터와 같은 역할, 본 랩에서는 미사용)
- 사이드카를 **공용 egress 프록시로 합치지 마세요.** 서명 신원이 공유되어 IAMAuthPolicy 가
  호출자를 구분하지 못하고, mTLS 동등성(다른 서비스 신원 403)이 깨집니다
- Lattice prefix list(IPv4 + **IPv6**) → 클러스터 SG 인바운드 허용 필수
  (`lattice/install-controller.sh` 가 처리)
- cache(TCP/redis)는 Lattice HTTP 리스너 전환 불가. TLS passthrough 경로에는
  IAMAuthPolicy(SigV4) 적용 불가 → 동일 클러스터 내부 통신 유지가 현실적 선택
- TLS passthrough 라우팅은 **SNI 기반**입니다. 클라이언트 SNI 가 TLSRoute `hostnames` 와
  일치하지 않으면 TLS 에러(exit 35)입니다
- mTLS → SigV4 매핑: 인증서 SAN 신원 → Pod IAM Role(IRSA/Pod Identity) 신원
- **end-to-end 암호화**가 필요하면 `TargetGroupPolicy` 에 `protocol: HTTPS` 와
  **`healthCheck.protocol: HTTPS` 를 함께** 지정하세요. 헬스체크 기본값이 HTTP 라
  누락하면 타겟이 `StatusCodeMismatch_400` 으로 영구히 UNHEALTHY 입니다
- `CLUSTER_ENDPOINT_PUBLIC_ACCESS=true` 는 랩 편의 설정입니다. 프로덕션은 `false` 로 두고
  프라이빗 엔드포인트만 사용하세요

## 파일명 변경 이력

`lattice/` 의 번호를 적용 순서(=Phase 순서)에 맞추고 Gateway 정의를 분리했습니다.

| 이전 | 현재 |
|---|---|
| `01-gateway-routes.yaml` | `01-gateway.yaml` (Gateway) + `02-backend-route.yaml` (HTTPRoute/TargetGroupPolicy) |
| `02-iamauthpolicy.yaml` | `04-iamauthpolicy.yaml` |
| `03-frontend-sigv4.yaml` | `03-frontend-sigv4.yaml` (변경 없음) |
| `04-cache-tls-passthrough.yaml` | `05-cache-tlsroute.yaml` (Gateway 재정의 제거) |
| `05-tls-passthrough-control.yaml` | `06-tls-passthrough-control.yaml` |
