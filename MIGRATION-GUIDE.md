# App Mesh → Amazon VPC Lattice 마이그레이션 가이드

실제 EKS 클러스터에서 전 단계를 실행·검증한 결과를 기록한 문서입니다.
문서의 모든 결과값은 추정이 아니라 아래 환경에서 실측한 값입니다.

| 항목 | 값 |
|---|---|
| 검증일 | 1차 2026-08-20 · 2차 재검증 2026-08-21 (`.env` 구조로 전 단계 재실행) |
| 계정 / 리전 | 061525506239 / ap-northeast-2 |
| 클러스터 | `appmesh-lattice-mig` (EKS 1.33, eksctl 0.224.0) |
| VPC | `vpc-0151a6dcd10c1c738` (lab-dmzvpc, GWLB 이그레스 방화벽 + 인터페이스 엔드포인트) |
| 노드 | t3.xlarge × 2, AL2023, **전부 프라이빗 서브넷** |
| Gateway API | CRD v1.2.0 (**experimental 채널**) / Controller v1.1.6 |
| App Mesh EOL | **2026-09-30** |

> **재현 전제 조건 4건** — 하나라도 빠지면 이 문서의 결과가 재현되지 않습니다.
> 1. Gateway API CRD 는 **experimental 채널**이어야 합니다. `standard` 에는 `TLSRoute` 가
>    없어 Phase 5 가 `no matches for kind TLSRoute` 로 실패합니다.
> 2. `GatewayClass` 는 **수동 생성**해야 합니다 (Helm 차트가 만들지 않음, §2-1).
> 3. Phase 5 대조군은 `tlsbackend-cert` Secret 을 **선행 생성**해야 Pod 가 기동합니다 (§5-2).
> 4. Pod별 IRSA 를 **먼저** 만들어야 합니다. Envoy XDS 접근(§0-3)과 SigV4 신원(§4-2)이
>    같은 역할을 씁니다.
>
> 매니페스트는 `*.yaml.tpl` 템플릿이고 값은 `.env` 에서 주입됩니다.
> 실행 절차는 `README.md`, 아래 본문의 값은 이 랩의 렌더링 결과입니다.

검증 대상 애플리케이션 (`demo` 네임스페이스)

```
frontend ──HTTP:80──▶ backend (nginx)
         └─TCP:6379─▶ cache   (redis)
서비스 디스커버리: Cloud Map (appmesh-test.local)
```

---

## 0. 개념 매핑

| App Mesh | VPC Lattice | 비고 |
|---|---|---|
| Mesh | Service Network | Gateway 리소스로 표현 |
| Virtual Service | Lattice Service | HTTPRoute 1개 = Service 1개 |
| Virtual Node | Target Group | K8s Service를 backendRef로 지정 |
| Virtual Router / Route | Listener / Listener Rule | HTTPRoute의 rules |
| Virtual Gateway | NLB / ALB | Lattice는 외부 유입을 직접 받지 않음 |
| Envoy 사이드카 | **없음** (관리형 데이터플레인) | Pod 스펙에서 제거 |
| Cloud Map DNS | Lattice DNS (또는 커스텀 도메인) | |
| mTLS | 관리형 TLS(HTTPS 리스너) + SigV4/IAM Auth Policy | 암호화와 인증이 분리됨. ACM 불필요(§4-1-1) |

핵심 차이는 **신원의 표현 방식**입니다. App Mesh mTLS는 인증서 SAN이 서비스 신원이었으나,
Lattice는 **Pod의 IAM Role**이 신원입니다. 따라서 Pod별 IRSA(또는 Pod Identity)가 전제 조건입니다.

---

## Phase 0. 사전 준비 — 환경 점검

### 0-1. Lattice prefix list를 클러스터 SG에 허용 (필수)

Lattice는 link-local 주소에서 Pod로 트래픽을 보냅니다. 이걸 놓치면 전부 타임아웃됩니다.

```bash
CLUSTER_SG=$(aws eks describe-cluster --name <cluster> \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' --output text)

for PL in "com.amazonaws.${REGION}.vpc-lattice" "com.amazonaws.${REGION}.ipv6.vpc-lattice"; do
  PL_ID=$(aws ec2 describe-managed-prefix-lists \
    --filters "Name=prefix-list-name,Values=${PL}" \
    --query 'PrefixLists[0].PrefixListId' --output text)
  aws ec2 authorize-security-group-ingress --group-id "$CLUSTER_SG" \
    --ip-permissions "IpProtocol=-1,PrefixListIds=[{PrefixListId=${PL_ID}}]"
done
```

실측: `pl-0cd842b438fee3b4b`(IPv4), `pl-06da045b37607c8a5`(IPv6) 2개를 허용했습니다.
Lattice DNS는 실제로 **IPv6 link-local(`fd00:ec2:80::a9fe:ab00`)로 해석**되었으므로
IPv6 prefix list 허용을 빠뜨리면 안 됩니다.

### 0-2. 프라이빗 서브넷 환경의 함정 (실제로 겪은 이슈)

프라이빗 전용 + 인터페이스 VPC 엔드포인트 구조에서는 **신규 클러스터의 SG가
엔드포인트 SG에 허용되어 있지 않아 노드 부트스트랩이 실패**합니다.

```
nodeadm[2321]: SDK ... retrying request EC2/DescribeInstances, attempt 14
[FAILED] Failed to start nodeadm-config.service - EKS Nodeadm Config.
fatal: operation error EC2: DescribeInstances, context deadline exceeded
```

노드는 `running`이지만 클러스터에 조인하지 않고, 노드그룹은 20분 이상 `CREATING`에 머뭅니다.

해결:
```bash
# ec2 / sts / ecr.api / ecr.dkr / logs 등 인터페이스 엔드포인트 SG에 443 허용
aws ec2 authorize-security-group-ingress --group-id <endpoint-sg> \
  --ip-permissions "IpProtocol=tcp,FromPort=443,ToPort=443,\
UserIdGroupPairs=[{GroupId=<new-cluster-sg>}]"
# 이후 부트스트랩 실패 인스턴스 종료 → ASG가 교체
```

> 이 VPC에 클러스터를 추가할 때마다 반복되는 작업입니다. 마이그레이션용 신규 클러스터를
> 만드는 경우(blue/green)라면 사전 체크리스트에 반드시 포함하세요.

### 0-3. Pod별 IAM 신원 준비

App Mesh 단계에서도 필요하고(Envoy XDS 접근), Lattice SigV4에서도 **그대로 재사용**됩니다.

```bash
# appmesh/create-irsa.sh 가 .env 값으로 아래를 수행합니다
for SA in backend cache frontend; do
  eksctl create iamserviceaccount --cluster <cluster> --namespace demo --name $SA \
    --attach-policy-arn arn:aws:iam::aws:policy/AWSAppMeshEnvoyAccess \
    --attach-policy-arn arn:aws:iam::aws:policy/AWSCloudMapDiscoverInstanceAccess \
    --override-existing-serviceaccounts --approve
done
```

Deployment에 `serviceAccountName`을 반드시 지정해야 합니다. 누락 시 Envoy가 이 로그를
남기며 영구히 Ready가 되지 않습니다(실제로 8시간 방치했습니다).

```
StreamAggregatedResources gRPC config stream ... closed: 7,
Unauthorized to perform appmesh:StreamAggregatedResources for
arn:aws:appmesh:...:mesh/<mesh>/virtualNode/backend_demo
```

---

## Phase 1. AS-IS 확인 (App Mesh 기준선)

전환 전에 기준선을 반드시 수치로 남깁니다. 나중에 회귀 판단 근거가 됩니다.

```bash
kubectl -n demo get pods            # 전부 2/2 (app + envoy) 확인
kubectl -n demo exec deploy/frontend -c app -- curl -s http://backend.appmesh-test.local/
kubectl -n demo exec deploy/frontend -c app -- \
  bash -c 'exec 3<>/dev/tcp/cache.appmesh-test.local/6379; printf "PING\r\n" >&3; head -c 7 <&3'

# Envoy 경유 여부는 admin(9901)으로 확인
kubectl -n demo port-forward <pod> 19901:9901 &
curl -s localhost:19901/clusters | grep -oE "cds_egress[^:]*" | sort -u
```

실측 기준선:

| 항목 | 결과 |
|---|---|
| HTTP `frontend → backend` | **200**, 3.4 ~ 6.4 ms (10회) |
| TCP `frontend → cache` | **+PONG** |
| Envoy egress 클러스터 | `..._backend_demo_http_80`, `..._cache_demo_tcp_6379` |
| Cloud Map 등록 | backend 2 / cache 1 / frontend 1 |

> `kubectl exec ... -c envoy` 안에서 `head`, `grep` 같은 도구가 없습니다.
> 통계 확인은 port-forward로 로컬에서 하는 것이 편합니다.

---

## Phase 2. Lattice 리소스 병행 구축 (무중단)

이 단계는 **기존 App Mesh 트래픽에 영향을 주지 않습니다.** 실제로 두 경로가 동시에 동작함을 확인했습니다.

### 2-1. 컨트롤러 설치

```bash
# Gateway API CRD — experimental 채널 필수 (Phase 5의 TLSRoute가 standard 채널에는 없음)
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.2.0/experimental-install.yaml

aws iam create-policy --policy-name VPCLatticeControllerIAMPolicy \
  --policy-document file://recommended-inline-policy.json   # 컨트롤러 리포지토리 제공

eksctl create iamserviceaccount --cluster <cluster> \
  --namespace aws-application-networking-system --name gateway-api-controller \
  --attach-policy-arn arn:aws:iam::<acct>:policy/VPCLatticeControllerIAMPolicy \
  --override-existing-serviceaccounts --approve

helm upgrade --install gateway-api-controller \
  oci://public.ecr.aws/aws-application-networking-k8s/aws-gateway-controller-chart \
  --version=v1.1.6 --namespace aws-application-networking-system \
  --set=serviceAccount.create=false --set=serviceAccount.name=gateway-api-controller \
  --set=defaultServiceNetwork=<sn-name> --set=clusterVpcId=<vpc-id> \
  --set=awsRegion=<region> --set=awsAccountId=<acct> --set=clusterName=<cluster>
```

`defaultServiceNetwork`를 주면 Service Network 생성과 VPC 연결까지 자동 처리됩니다.

> **주의:** Helm 차트가 GatewayClass를 만들어주지 않습니다. 직접 적용해야 합니다.
> 이걸 놓치면 Gateway가 `PROGRAMMED` 되지 않고 원인 파악이 어렵습니다.

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: amazon-vpc-lattice
spec:
  controllerName: application-networking.k8s.aws/gateway-api-controller
```

### 2-2. App Mesh 리소스 변환

Mesh → Gateway (Gateway 는 `01-gateway.yaml` 한 곳에서만 정의합니다. 라우트 파일이
Gateway 를 다시 선언하면 재적용 순서에 따라 리스너가 사라집니다):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: appmesh-lattice-mig-sn
  namespace: aws-application-networking-system
spec:
  gatewayClassName: amazon-vpc-lattice
  listeners:
    - name: http
      protocol: HTTP
      port: 80
    # Phase 5(TLSRoute)용 리스너. 여기 함께 두고 라우트 파일에서는 참조만 합니다.
    - name: tls
      protocol: TLS
      port: 443
      tls:
        mode: Passthrough
      allowedRoutes:
        namespaces:
          from: All
```

VirtualService + VirtualRouter + Route → HTTPRoute (가중치도 그대로 이관 가능):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: backend
  namespace: demo
spec:
  parentRefs:
    - name: appmesh-lattice-mig-sn
      namespace: aws-application-networking-system
      sectionName: http
  rules:
    - matches:
        - path: { type: PathPrefix, value: / }
      backendRefs:
        - name: backend
          kind: Service
          port: 80
          weight: 100
```

VirtualNode 헬스체크 → TargetGroupPolicy:

```yaml
apiVersion: application-networking.k8s.aws/v1alpha1
kind: TargetGroupPolicy
metadata:
  name: backend
  namespace: demo
spec:
  targetRef: { group: "", kind: Service, name: backend }
  protocol: HTTP
  protocolVersion: HTTP1
  healthCheck:
    enabled: true
    path: /
    port: 80
    protocol: HTTP
    healthyThresholdCount: 2
    unhealthyThresholdCount: 3
    intervalSeconds: 5
    timeoutSeconds: 2
```

### 2-3. 검증 결과 (병행 운영)

```bash
kubectl -n demo get httproute backend \
  -o jsonpath='{.metadata.annotations.application-networking\.k8s\.aws/lattice-assigned-domain-name}'
aws vpc-lattice list-targets --target-group-identifier <tg-id>
```

| 항목 | 결과 |
|---|---|
| HTTPRoute status | `Accepted=True`, `ResolvedRefs=True` |
| Lattice Service | `backend-demo` **ACTIVE** |
| Target Group | `k8s-demo-backend-*` (IP 타입), 타겟 2개 **HEALTHY** |
| **App Mesh 경로** | 200, 3.4 ~ 6.4 ms |
| **Lattice 경로** | 200, 4.1 ~ 10.2 ms (첫 요청만 1.03 s) |

**Envoy 사이드카가 살아있는 상태에서 두 경로가 동시에 200을 반환합니다.**
따라서 이 단계까지는 롤백이 자유롭고, 서비스 단위로 천천히 진행할 수 있습니다.

첫 요청 1.03초는 연결 수립 오버헤드입니다. 워밍업 없이 지연에 민감한 서비스라면
전환 직후 첫 요청 지연을 감안해야 합니다.

---

## Phase 3. 사이드카 제거 (전환 지점)

```bash
kubectl label ns demo appmesh.k8s.aws/sidecarInjectorWebhook=disabled --overwrite
kubectl -n demo rollout restart deploy/backend deploy/frontend
```

### 3-1. 결과

| 항목 | 결과 |
|---|---|
| Pod 구성 | `2/2 (nginx, envoy)` → **`1/1 (nginx)`** |
| Lattice Target Group | 신규 Pod IP 자동 등록 **HEALTHY**, 구 IP는 **DRAINING** |
| Lattice 경유 | 200, 5.7 ~ 9.2 ms |

Target Group 갱신은 컨트롤러가 자동으로 처리하고, 구 타겟을 DRAINING으로 빼기 때문에
**Lattice 경로 자체는 무중단**이었습니다.

### 3-2. ⚠ 가장 중요한 발견 — DNS stale 구간

사이드카를 제거한 직후, **기존 Cloud Map 경로가 약 4.5 ~ 5분간 완전히 실패**했습니다.

```
$ curl http://backend.appmesh-test.local/
HTTP 000    (exit code 7, connection refused)
```

원인 추적:

| 조회 경로 | 응답 |
|---|---|
| Cloud Map API (`list-instances`) | 신규 IP `10.11.40.24`, `10.11.76.115` ✅ |
| Route 53 PHZ 레코드 | 신규 IP, **TTL 300** ✅ |
| VPC resolver 직접 조회 (`10.11.0.2`) | 신규 IP ✅ |
| **CoreDNS 경유 (Pod가 실제 쓰는 경로)** | **구 IP `10.11.53.173`, `10.11.71.147`** ❌ |

즉 컨트롤 플레인은 즉시 갱신되었지만, **Cloud Map A 레코드의 TTL 300초** 때문에
resolver 계층에 구 Pod IP가 남아 있었습니다. CoreDNS는 `cache 30`이었으나
상위 TTL이 지배적이었습니다.

시간대별 CoreDNS 응답 (실측):

```
00:45:47  10.11.71.147, 10.11.53.173   ← 구 IP (종료된 Pod)
00:46:31  10.11.53.173, 10.11.71.147   ← 구 IP
00:47:14  10.11.40.24,  10.11.76.115   ← 신규 IP 로 전환
00:47:58  10.11.76.115, 10.11.40.24    ← 정상
```

Pod 재기동(≈00:42:30)부터 약 4.5분간 구 경로가 블랙홀이었습니다.

**완화책 (반드시 적용):**

1. 마이그레이션 **전에** Cloud Map 서비스의 DNS TTL을 하향 (300s → 15~30s).
   최소 TTL×2 만큼 기다린 뒤 전환을 시작합니다.
2. 또는 **blue/green 전략**을 씁니다. 새 네임스페이스에 사이드카 없는 사본을 배포하고
   호출 측을 전환하면 이 구간이 발생하지 않습니다.
   실제로 구현·측정해 **실패 요청 0건**을 확인했습니다 → **부록 C**
3. in-place가 불가피하면 **점검 시간대**에 수행합니다.

> AWS 블로그가 in-place를 "다운타임을 감내할 수 있는 경우"로 한정한 이유가 이 구간입니다.
> 문서에 수치가 없어 실측했습니다.

### 3-2-1. 완화책 1(TTL 하향)의 효과 — 실측

같은 클러스터에서 TTL만 300s → 30s 로 낮추고 전환을 재실행했습니다.
관측은 마이그레이션 대상 밖의 별도 Pod(메시 미참여)에서 3초 간격으로 수행했습니다.

```bash
aws servicediscovery update-service --id <service-id> \
  --service '{"DnsConfig":{"DnsRecords":[{"Type":"A","TTL":30}]}}'
```

TTL 변경은 Route 53 PHZ 레코드에 즉시 반영됩니다(확인 완료). 다만 **기존 TTL 300으로
캐시된 응답이 만료될 때까지 최대 300초를 더 기다린 뒤** 전환해야 효과가 납니다.

시간대별 관측 (전환 = `rollout restart` 02:08:17):

```
02:08:20  dns=10.11.56.196,10.11.87.65  http=200    ← 구 IP, 정상
02:08:23  dns=10.11.56.196,10.11.87.65  http=503    ← 구 Pod 종료 시작 (Envoy draining)
  …        (503 지속)
02:08:51  dns=10.11.56.196,10.11.87.65  http=503
02:08:54  dns=10.11.56.196,10.11.87.65  http=000    ← 구 Pod 소멸
02:08:59  dns=10.11.40.24,10.11.85.13   http=200    ← 신규 IP 로 전환, 회복
```

| 항목 | TTL 300s | TTL 30s |
|---|---|---|
| 구 경로 실패 구간 | **약 4.5 ~ 5분** | **약 36초** (02:08:23 → 02:08:59) |
| 실패 양상 | 연결 거부 (exit 7 / HTTP 000) | 대부분 **503**, 마지막 수초만 000 |

실패 구간이 TTL 값에 거의 선형으로 비례합니다. TTL 하향은 코드 변경도 재배포도 필요 없는
단일 API 호출이므로, in-place 전환을 택한다면 **반드시 선행**해야 하는 조치입니다.

> 실패 양상이 503으로 바뀐 이유: 구 Pod 가 종료되는 동안 Envoy 사이드카가 살아 있어
> 업스트림(nginx) 없이 503을 반환합니다. 완전히 소멸한 뒤에야 연결 거부(000)가 됩니다.
> 즉 **HTTP 5xx 도 DNS stale 구간의 징후**이므로 모니터링에서 놓치지 않도록 하세요.

### 3-3. 앱 코드 수정을 피하는 방법

호출 측이 기존 도메인을 계속 쓰게 하려면 Lattice Service에 커스텀 도메인을 지정하고,
Route 53 PHZ에서 기존 이름을 Lattice DNS로 CNAME 처리합니다. 이 경로를 쓰면
애플리케이션 엔드포인트를 바꾸지 않고 전환할 수 있습니다.

---

## Phase 4. mTLS → SigV4 / IAM 전환

App Mesh mTLS는 두 가지 역할을 겸했습니다. Lattice에서는 분리됩니다.

| mTLS의 역할 | Lattice 대체 |
|---|---|
| 전송 암호화 | 관리형 TLS (인증서 발급·순환 불필요) |
| 상호 신원 검증 (인증서 SAN) | **SigV4 서명 + IAM Auth Policy (Pod IAM Role)** |

SPIRE / ACM Private CA 운영 부담이 사라지는 것이 실질적인 이득입니다.

### 4-1. 클라이언트 측 — SigV4 서명

앱 코드 수정 없이 처리하려면 `aws-sigv4-proxy` 사이드카를 씁니다.
**애플리케이션이 바꾸는 것은 베이스 URL 하나**이고, 서명·자격증명은 코드에 등장하지 않습니다.

```yaml
      serviceAccountName: frontend        # Phase 0에서 만든 IRSA 재사용
      containers:
        - name: app
          env:
            - name: BACKEND_URL          # http://backend.appmesh-test.local → 아래로 교체
              value: http://localhost:8080
        - name: sigv4-proxy
          image: public.ecr.aws/aws-observability/aws-sigv4-proxy:1.8
          args:
            - --name
            - vpc-lattice-svcs
            - --region
            - ap-northeast-2
            - --host                      # ★ 대상을 프록시에 고정
            - <backend 의 Lattice 도메인>   #   → 앱은 Host 헤더를 세팅하지 않아도 됨
            - --unsigned-payload          # 스트리밍/대용량 바디 대응
            - --upstream-url-scheme       # ★ 필수
            - http
            - --log-failed-requests
          ports: [{ containerPort: 8080 }]
```

실측 확인 (IAM 인증이 켜진 상태):

```bash
$ curl http://localhost:8080/            # Host 헤더 없음
200
$ curl http://localhost:8080/index.html  # 경로 포함
200
```

자격증명은 IRSA/Pod Identity 가 표준 AWS SDK 자격증명 체인으로 넣어주므로 프록시가 그대로
사용합니다. 앱은 물론 Deployment 에도 키를 넣지 않습니다.

> `--host` 없이 앱이 `-H "Host: <lattice-domain>"` 을 붙이는 방식도 동작합니다.
> 커스텀 도메인을 쓰면서 서명 대상 호스트를 따로 지정해야 하면 `--sign-host` 를 씁니다.

**사이드카 블록을 서비스마다 손으로 넣는 것을 피하려면** 어노테이션 기반 자동 주입을 씁니다.
`aws-observability/aws-sigv4-proxy-admission-controller` 가 App Mesh 의 사이드카 인젝터와
같은 역할을 합니다(본 검증에서는 사용하지 않았습니다). Kyverno 등 범용 정책 엔진의 mutate
규칙, Helm 라이브러리 차트로 공통화하는 방법도 있습니다.

> **공용 egress 프록시로 대체하지 마세요.** 프록시 Deployment 하나를 여러 서비스가 공유하면
> 서명 신원이 하나로 합쳐져 `IAMAuthPolicy` 의 Principal 이 호출자를 구분하지 못합니다.
> §4-3 의 "다른 서비스 신원 403" 이 성립하지 않게 되고, mTLS 의 SAN 기반 신원 검증과
> 동등하다는 성질이 사라집니다. 사이드카를 유지해 **Pod 단위 신원**을 지키세요.

역할에 Invoke 권한 추가:

```bash
bash scripts/grant-lattice-invoke.sh            # 계획만 출력 (IAM 변경 없음)
bash scripts/grant-lattice-invoke.sh --apply    # 적용

# 스크립트가 수행하는 내용
aws iam put-role-policy --role-name <frontend-role> --policy-name LatticeInvoke \
  --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Allow",
    "Action":"vpc-lattice-svcs:Invoke","Resource":"*"}]}'
```

대상 역할은 `.env` 의 `FRONTEND_IAM_ROLE_ARN`, 비어 있으면 `demo/frontend` SA 의
`eks.amazonaws.com/role-arn` 어노테이션에서 자동 조회합니다.

> **함정 1 — `--upstream-url-scheme http`**
> sigv4-proxy는 기본적으로 upstream을 **HTTPS**로 보냅니다. Lattice 리스너가 HTTP:80이면 502입니다.
> ```
> unable to proxy request  error="Get \"https://...on.aws/\":
>   read tcp ...->169.254.171.0:443: read: connection reset by peer"
> ```
> 서명 자체는 성공하고 프록시 단계에서 실패하므로, 로그를 봐야 원인이 보입니다.

> **함정 2 — HTTPS 리스너의 `certificateRefs`**
> Gateway 에 HTTPS 리스너를 추가할 때 `tls.certificateRefs` 를 빼면 CRD 가 거부합니다.
> ```
> The Gateway is invalid: spec.listeners[1].tls: Invalid value: "object":
>   no such key: certificateRefs evaluating rule:
>   certificateRefs or options must be specified when mode is Terminate
> ```
> **커스텀 도메인이나 ACM 인증서가 필요한 것이 아닙니다.** `certificateRefs` 는 Gateway API
> 스펙 요건일 뿐이고 컨트롤러는 사용하지 않습니다. 더미 값을 넣으면 통과합니다.
> ```yaml
>   - name: https
>     protocol: HTTPS
>     port: 443
>     tls:
>       mode: Terminate
>       certificateRefs:
>         - name: unused        # 스펙상 필수, 컨트롤러는 무시
> ```
> 이 상태로 **Lattice 가 자기 생성 FQDN 에 대해 관리형 인증서를 자동 발급**합니다.
> 실측(§4-1-1)에서 `customDomainName=null`, `certificateArn=null` 로 HTTPS 리스너가
> 생성되고 SigV4 호출이 200 이었습니다.
>
> 커스텀 도메인을 쓸 때만 ACM 인증서(BYOC)가 필요합니다.
> `tls.options` 에 `application-networking.k8s.aws/certificate-arn` 을 지정하거나,
> 라우트의 `hostnames` 와 일치하는 ACM 인증서를 컨트롤러가 자동 탐색하게 합니다.

### 4-1-1. mTLS 의 전송 암호화를 어디까지 대체할 수 있는가 — 실측

mTLS 는 암호화와 신원 검증을 겸했습니다. Lattice 에서는 구간별로 나뉩니다.

| 구간 | 구성 | ACM 필요 | 실측 |
|---|---|---|---|
| 클라이언트 → Lattice | HTTPS 리스너 (`mode: Terminate`) | **불필요** | **200** |
| Lattice → Pod | `TargetGroupPolicy` `protocol: HTTPS` | 불필요 (자체 서명 허용) | **200** |
| 상호 신원 검증 | `IAMAuthPolicy` (SigV4) | 불필요 | 403/200/403 |

**두 구간을 모두 켜면 mTLS 의 전송 암호화와 동등한 end-to-end 암호화가 됩니다.**
`bluegreen/07-backend-tls.yaml.tpl` 이 이 구성을 담고 있습니다.

실측 결과 (green 스택, `IAMAuthPolicy` 적용 상태):

```bash
# Gateway 리스너 (01-gateway.yaml 단일 정의)
http/HTTP/80   https/HTTPS/443   tls/TLS/8443
http: Accepted=True    https: Accepted=True    tls: Accepted=True

# Lattice Service 리스너
backend-demo-green-443-https   443   HTTPS
backend-demo-green-80-http     80    HTTP

# 커스텀 도메인/인증서 미설정 확인
{"customDomainName": null, "certificateArn": null, "authType": "AWS_IAM"}

# sigv4-proxy --upstream-url-scheme https 로 호출
수동 사이드카 : 200  0.094 / 0.008 / 0.004 / 0.005 / 0.004 s
자동 주입     : 200  200  200
익명(서명 없음) HTTPS 직접 호출 : 403
```

`--host` 에 포트를 붙이지 않아도 됩니다. HTTPS 기본 포트가 443 이므로 프록시가 그대로
443 으로 접속하고, 서명 호스트도 도메인만 남아 `--sign-host` 가 불필요합니다.
**HTTPS 리스너를 443 에 두는 것이 이 이유로 유리합니다.** 443 이 아닌 포트를 쓰면
`--host <domain>:<port>` + `--sign-host <domain>` 을 함께 지정해야 하고,
자동 주입은 `sign-host` 어노테이션이 없어 사용할 수 없습니다.

> **함정 3 — 리스너 포트를 바꿔도 Lattice 리스너가 갱신되지 않습니다.**
> Gateway 의 리스너 포트를 8443 → 443 으로 바꿔도 이미 만들어진 Lattice 리스너는
> 그대로 남았습니다(6회 25초 간격 관측, 총 2분 30초 동안 변화 없음).
> HTTPRoute 의 해당 `parentRef` 를 제거해 리스너를 삭제한 뒤 다시 붙여야 재생성됩니다.
> ```bash
> kubectl -n <ns> patch httproute <name> --type=json -p='[{"op":"remove","path":"/spec/parentRefs/1"}]'
> # 리스너 삭제 확인 후
> kubectl apply -f rendered/.../<route>.yaml
> ```
> 포트 설계를 처음에 확정하는 편이 낫습니다.

Lattice → Pod 구간 재암호화는 백엔드가 TLS 를 종료해야 하고
`TargetGroupPolicy` 에 `protocol: HTTPS` 와 **`healthCheck.protocol: HTTPS`** 를 함께
지정해야 합니다. 아래 §4-1-2 에서 실측했습니다.

### 4-1-2. Lattice → Pod 재암호화 — 실측

TLS 를 종료하는 nginx(8443, 자체 서명)를 green backend 로 세우고 측정했습니다.

**`healthCheck.protocol` 을 빼면 타겟이 영구히 UNHEALTHY 입니다.** 헬스체크 기본값이
HTTP 라서 TLS 포트로 평문 요청이 나가고, nginx 가 400 을 반환합니다.

```
# TargetGroupPolicy: protocol: HTTPS,  healthCheck.protocol 미지정
config:  protocol=HTTPS  protocolVersion=HTTP1  hcProtocol=HTTP  hcPort=8443

ip             port   reason                   status
10.11.88.145   8443   StatusCodeMismatch_400   UNHEALTHY
10.11.47.2     8443   StatusCodeMismatch_400   UNHEALTHY
```

`healthCheck.protocol: HTTPS` 를 추가하면 즉시 정상이 됩니다(25초 내 반영).

```
config:  hcProtocol=HTTPS

ip             port   reason   status
10.11.88.145   8443   None     HEALTHY
10.11.47.2     8443   None     HEALTHY
```

end-to-end 호출 (클라이언트 → HTTPS:443 → Lattice → HTTPS:8443 → Pod, SigV4 적용):

```bash
$ curl -s -w " %{http_code} %{time_total}s\n" http://localhost:8080/
backend-tls-ok  200  0.120s      # 첫 요청
backend-tls-ok  200  0.009s
backend-tls-ok  200  0.005s
backend-tls-ok  200  0.004s
backend-tls-ok  200  0.004s

# 서명 없는 직접 호출
$ curl -sk https://backend-tls-demo-green-....on.aws/     → 403
```

응답 본문 `backend-tls-ok` 이 TLS 종료 백엔드에서 온 것을 확인해 줍니다.
자체 서명 인증서로 동작하며 CA/신뢰 번들 설정이 필요하지 않습니다
(Lattice 는 백엔드 인증서를 검증하지 않습니다).

> 부수 관찰: Target Group 설정의 `port` 가 서비스 포트(8443)가 아니라 `80` 으로 표시됩니다.
> 실제 타겟은 8443 에 등록되고 통신도 정상이라 동작에는 영향이 없습니다.

### 4-2. 서비스 측 — IAM Auth Policy

```yaml
apiVersion: application-networking.k8s.aws/v1alpha1
kind: IAMAuthPolicy
metadata:
  name: backend-auth
  namespace: demo
spec:
  targetRef:
    group: gateway.networking.k8s.io
    kind: HTTPRoute
    name: backend
  policy: |
    {
      "Version": "2012-10-17",
      "Statement": [{
        "Effect": "Allow",
        "Principal": { "AWS": "<frontend Pod IAM Role ARN>" },
        "Action": "vpc-lattice-svcs:Invoke",
        "Resource": "*",
        "Condition": {
          "StringEquals": { "vpc-lattice-svcs:SourceVpc": "vpc-0151a6dcd10c1c738" }
        }
      }]
    }
```

적용하면 Lattice Service의 `authType`이 `NONE` → `AWS_IAM`으로 전환됩니다.

`Principal` 은 frontend Pod 의 IAM Role(IRSA) ARN 입니다. 이 값은 클러스터 생성 후에야
확정되므로 매니페스트에 박아 두면 다른 환경에서 재사용할 수 없습니다.
`render.sh` 가 `demo/frontend` SA 어노테이션에서 자동 조회하며, IRSA 생성
(`appmesh/create-irsa.sh`) 이후에 렌더링해야 올바른 값이 들어갑니다.

### 4-3. 검증 결과 — mTLS와 동등한지

3가지 경우를 모두 실측했습니다.

| # | 호출 주체 | 결과 | 의미 |
|---|---|---|---|
| 1 | 서명 없음 (익명) | **403** | 무인증 차단 |
| 2 | `frontend` 신원 + 서명 | **200** (4.7 ~ 42 ms) | 허가된 서비스 통과 |
| 3 | `cache` 신원 + 서명 | **403** | **다른 서비스 신원 차단** |

```
# 1: 서명 없는 요청
AccessDeniedException: User: anonymous is not authorized to perform:
  vpc-lattice-svcs:Invoke on resource: arn:aws:vpc-lattice:...:service/svc-091a914f73e51367c/
  because no service-based policy allows the vpc-lattice-svcs:Invoke action

# 3: cache 신원 (IAM에 Invoke Allow는 있으나 Auth Policy Principal 아님)
AccessDeniedException: User: arn:aws:sts::061525506239:assumed-role/...Role1-z3IS11uEBLKn/...
  is not authorized to perform: vpc-lattice-svcs:Invoke ...
```

3번이 핵심입니다. `cache` 역할에는 `vpc-lattice-svcs:Invoke` 권한을 **부여했는데도** 403입니다.
Auth Policy의 Principal이 아니기 때문입니다. 즉 **호출자 IAM 권한과 서비스 측 인가가
독립적으로 이중 적용**되며, 이는 mTLS의 SAN 기반 신원 검증과 동등한 서비스 단위 인가입니다.

### 4-4. 단계적 적용 순서 (권장)

한 번에 조이면 장애 시 원인 분리가 어렵습니다.

1. `authType=NONE` 상태로 트래픽만 Lattice로 전환 → 경로 검증
2. sigv4-proxy 사이드카 투입 → 서명 경로가 200인지 확인 (인증은 아직 OFF)
3. IAMAuthPolicy 적용 → `AWS_IAM` 전환, 익명 403 확인
4. Principal을 실제 호출자만으로 축소, `SourceVpc` 등 Condition 강화

---

## Phase 5. TCP 서비스 (`cache` / redis) — 결론: 그대로는 전환 불가

가장 판단이 필요했던 부분이라 대조 실험으로 원인을 분리했습니다.

### 5-1. 시도 — TLS passthrough

> **전제 — `TLSRoute` 는 experimental 채널 CRD 입니다.**
> `standard-install.yaml` 로 CRD 를 설치하면 아래 매니페스트가 적용되지 않습니다.
> ```
> error: unable to recognize "05-cache-tlsroute.yaml": no matches for kind
>   "TLSRoute" in version "gateway.networking.k8s.io/v1alpha2"
> ```
> 확인:
> ```bash
> kubectl get crd tlsroutes.gateway.networking.k8s.io \
>   -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/channel}'   # → experimental
> ```

```yaml
# Gateway (01-gateway.yaml — Gateway 는 이 파일에서만 정의)
    - name: tls
      protocol: TLS
      port: 8443            # 443 은 HTTPS(Terminate) 리스너가 사용
      tls:
        mode: Passthrough
---
# TLSRoute (v1alpha2)
spec:
  hostnames: [cache.appmesh-test.local]
  parentRefs:
    - { name: appmesh-lattice-mig-sn, namespace: aws-application-networking-system, sectionName: tls }
  rules:
    - backendRefs: [{ name: cache, kind: Service, port: 6379 }]
```

> **포트 이력** — 1차 실측은 passthrough 리스너를 **443** 에 두고 측정했습니다.
> 이후 mTLS 전송 암호화 대체(§4-1-1)를 위해 443 을 HTTPS 리스너에 넘기고 passthrough 를
> 8443(`LATTICE_TLS_PASSTHROUGH_PORT`)으로 옮겼고, **8443 에서 회귀 검증을 완료했습니다.**
>
> | 항목 | 443 (1차) | 8443 (이전 후) |
> |---|---|---|
> | TLSRoute | `Accepted=True` `ResolvedRefs=True` | 동일 |
> | Listener | `...-443-tls` TLS_PASSTHROUGH | `...-8443-tls` TLS_PASSTHROUGH |
> | Target | UNAVAILABLE / HealthCheckDisabled | 동일 |
> | SNI 일치 | 200 `tls-passthrough-ok` | **200 `tls-passthrough-ok`** |
> | SNI 불일치 | exit 35 | **exit 35** |
> | 평문 TCP | Connection reset by peer | **Connection reset by peer** |
>
> 결론과 실패 양상이 포트와 무관하게 동일합니다.

리소스는 정상 생성됩니다. (아래는 2차 재검증 값, 1차와 동일)

| 항목 | 결과 |
|---|---|
| Gateway TLS 리스너 | `Accepted=True` |
| TLSRoute | `Accepted=True`, `ResolvedRefs=True` |
| Lattice Service | `cache-demo` **ACTIVE** |
| Listener | `cache-demo-443-tls` (**TLS_PASSTHROUGH**) |
| Target Group | `protocol=TCP`, `port=80`, `healthCheck=false` |
| Target | `10.11.88.145:6379` — **UNAVAILABLE** (`reason=HealthCheckDisabled`) |

그러나 redis 접속은 어느 방식으로도 실패합니다.

```
# 1) 평문 TCP 로 TLS 리스너에 접속
$ exec 3<>/dev/tcp/cache-demo-....on.aws/443; printf 'PING\r\n' >&3
head: error reading 'standard input': Connection reset by peer     (exit 1)

# 2) SNI 를 TLSRoute hostname 에 맞춘 정상 TLS 핸드셰이크
$ curl -sk --connect-to 'cache.appmesh-test.local:443:<lattice-dns>:443' \
    https://cache.appmesh-test.local/
HTTP 000                                                          (exit 28, timeout)
```

2번이 중요합니다. **라우팅과 SNI 는 문제없이 통과하지만 백엔드(redis)가 TLS 핸드셰이크에
응답하지 못해 타임아웃**됩니다. 즉 막히는 지점은 Lattice 가 아니라 백엔드입니다.
같은 리스너에 TLS 를 종료하는 백엔드를 붙인 §5-2 대조군이 이를 확정합니다.

또한 TCP 헬스체크는 지원되지 않습니다.

```
The TargetGroupPolicy "cache" is invalid: spec.healthCheck.protocol:
  Unsupported value: "TCP": supported values: "HTTP", "HTTPS"
```

따라서 `05-cache-tlsroute.yaml` 의 `TargetGroupPolicy` 는 `protocol: TCP` 만 두고
`healthCheck` 를 넣지 않습니다. 이 상태로는 정상 생성되며, 타겟이 `UNAVAILABLE` 로
표시되어도 트래픽은 차단되지 않습니다(§5-3).

### 5-2. 대조군 — TLS를 말하는 백엔드라면?

원인을 분리하기 위해 TLS를 직접 종료하는 nginx(8443, 자체 서명 인증서)를 같은 TLS 리스너에 붙였습니다.

인증서 Secret 을 **먼저** 만들어야 대조군 Pod 가 기동합니다.

```bash
openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
  -keyout /tmp/tls.key -out /tmp/tls.crt \
  -subj "/CN=tlsbackend.appmesh-test.local" \
  -addext "subjectAltName=DNS:tlsbackend.appmesh-test.local"
kubectl -n demo create secret tls tlsbackend-cert --cert=/tmp/tls.crt --key=/tmp/tls.key
kubectl apply -f rendered/lattice/06-tls-passthrough-control.yaml
```

```bash
# SNI = TLSRoute hostname 으로 지정
curl -k --connect-to "tlsbackend.appmesh-test.local:443:<lattice-dns>:443" \
  https://tlsbackend.appmesh-test.local/
→ tls-passthrough-ok      HTTP 200   ✅

# SNI = Lattice 생성 도메인 (TLSRoute hostname 불일치)
curl -k https://<lattice-dns>/
→ exit code 35 (TLS error)          ❌
```

### 5-3. 결론

| 확인 사항 | 결과 |
|---|---|
| Lattice TLS passthrough 동작 | **정상 동작함** |
| 라우팅 기준 | **SNI 기반** — TLSRoute `hostnames`와 SNI가 일치해야 함 |
| 타겟 `UNAVAILABLE` (HealthCheckDisabled) | **트래픽을 차단하지 않음** (정상 통신됨) |
| TCP 헬스체크 | **미지원** (HTTP/HTTPS만) |
| 평문 TCP 서비스 (redis 등) | **전환 불가** — 백엔드가 TLS를 말해야 함 |
| TLS passthrough 경로의 IAM 인증 | **적용 불가** (SigV4는 HTTP 계층) |

따라서 평문 TCP 서비스의 선택지는 셋입니다.

1. **백엔드에 TLS를 적용**하고 TLSRoute로 전환 (예: redis `--tls-port`).
   단 IAM 인증은 적용되지 않으므로 인가는 SG/네트워크 계층에 의존합니다.
2. **Lattice 대상에서 제외**하고 클러스터 내부 통신(ClusterIP/Headless)을 유지.
   동일 클러스터 내부 캐시라면 이 선택이 가장 단순하고 합리적입니다.
3. VPC 경계를 넘어야 한다면 **Lattice Resource Configuration**(TCP 리소스) 검토.

> 실무 판단: `cache`처럼 동일 클러스터 내부에서만 쓰이는 평문 캐시는
> 억지로 Lattice에 올릴 이유가 없습니다. 2번이 적절합니다.

---

## Phase 6. 정리

```bash
kubectl delete -f rendered/appmesh/03-frontend.yaml -f rendered/appmesh/02-cache-tcp.yaml \
  -f rendered/appmesh/01-backend-http.yaml -f rendered/appmesh/00-mesh.yaml
helm -n appmesh-system uninstall appmesh-controller
# Cloud Map 네임스페이스/서비스도 함께 정리
```

---

## 부록 A. 롤백 절차 (실행 검증됨)

Phase 3 이후에도 App Mesh 컨트롤러와 Mesh/VirtualNode 를 남겨 두면 AS-IS 로 되돌릴 수 있습니다.
아래 순서를 실제로 실행해 기준선까지 복구되는 것을 확인했습니다.

```bash
# 1) Lattice 리소스 제거 (Lattice Service / Target Group 이 함께 삭제됨)
kubectl -n demo delete iamauthpolicy backend-auth
kubectl -n demo delete httproute backend
kubectl -n demo delete tlsroute cache tlsbackend
kubectl -n demo delete targetgrouppolicy backend cache
kubectl -n aws-application-networking-system delete gateway <service-network-name>

# 2) Envoy 사이드카 복원
kubectl label ns demo appmesh.k8s.aws/sidecarInjectorWebhook=enabled --overwrite
kubectl apply -f rendered/appmesh/03-frontend.yaml     # sigv4-proxy → AS-IS 버전
kubectl -n demo rollout restart deploy/backend deploy/frontend deploy/cache
```

관찰된 동작:

| 항목 | 결과 |
|---|---|
| 라우트(HTTPRoute/TLSRoute) 삭제 | 대응 Lattice **Service 와 Target Group 모두 삭제** |
| `Gateway` 삭제 | Lattice **Service Network 는 유지됨** (`defaultServiceNetwork` 로 관리되기 때문) |
| Gateway 재적용 | 기존 Service Network 에 재연결, 신규 Lattice Service ID 발급 |
| 사이드카 복원 | `rollout restart` 만으로 전부 `2/2` 복구, Envoy egress 클러스터 재생성 |

Lattice Service 의 도메인은 재생성 시 **바뀝니다**(서비스 ID 기반). 호출 측이 Lattice 생성
도메인을 직접 쓰고 있으면 롤백 후 재전환 시 엔드포인트가 달라집니다.
커스텀 도메인 + Route 53 CNAME 을 쓰면 이 문제가 사라집니다(§3-3).

## 부록 B. 2차 재검증 기록 (2026-08-21)

`.env` + `*.yaml.tpl` 구조로 재작성한 매니페스트로 Phase 1~5 전체를 다시 실행했습니다.

| Phase | 검증 항목 | 결과 |
|---|---|---|
| 1 | AS-IS 기준선 | HTTP **200** (3.4~7.6 ms), TCP **+PONG**, Envoy egress 클러스터 2개, Cloud Map 2/1/1 |
| 2 | Gateway 단일 정의 | `Accepted=True` `Programmed=True`, `http`/`tls` 리스너 **모두 Accepted** |
| 2 | 병행 운영 | App Mesh 200 + Lattice 200 동시 성립, TG 타겟 2개 **HEALTHY** |
| 3 | 사이드카 제거 | `2/2 → 1/1`, Lattice 경로 무중단 |
| 3 | DNS stale (TTL 30) | 실패 구간 **약 36초** (TTL 300 대비 1/8) |
| 4 | IAM 인증 | `authType` NONE → **AWS_IAM**, 익명 **403** / frontend **200** / cache 신원 **403** |
| 5 | TLSRoute | `Accepted=True`, `cache-demo` ACTIVE, `TLS_PASSTHROUGH` 리스너 생성 |
| 5 | `TargetGroupPolicy` (TCP) | `healthCheck` 제거 후 **정상 생성** |
| 5 | 평문 redis | 전환 **불가** (reset / handshake timeout) |
| 5 | 대조군 (TLS 종료 백엔드) | SNI 일치 **200**, SNI 불일치 **exit 35** |

1차와 달라진 값은 §실측 요약의 비교 표에 정리했습니다.
결론(무엇이 되고 무엇이 안 되는가)은 두 차례 모두 동일했습니다.

---

## 부록 C. blue/green 전환 방식 (실행 검증됨)

§3-2 의 DNS stale 구간은 **in-place 전환의 고유 비용**입니다. blue/green 으로 전환하면
이 구간이 발생하지 않습니다. 실제로 구현해 측정했습니다.

### C-1. 왜 실패 구간이 0 인가

in-place 가 실패한 원인은 Lattice 전환 자체가 아니라 **backend Pod 를 교체해서 Cloud Map A
레코드에 캐시된 IP 가 무효화된 것**입니다. blue/green 은 blue 의 Pod 와 Cloud Map 등록을
끝까지 건드리지 않습니다. green 은 처음부터 다른 엔드포인트를 쓰므로 stale 이 성립할 대상이
없고, 전환 순간에도 양쪽이 모두 정상이므로 blackhole 이 생기지 않습니다.

### C-2. 구성 — 네임스페이스 단위

```
demo (blue, 끝까지 유지)              demo-green (green, 신규)
  label mesh=<mesh> → 사이드카 주입      label 없음 → 사이드카 주입 안 됨
  backend  2/2 (nginx+envoy)            backend  1/1 (nginx)   → Lattice HTTPRoute
  cache    2/2 (redis+envoy)            cache    1/1 (redis)   → ClusterIP
  frontend 2/2 (app+envoy)              frontend 2/2 (app+sigv4-proxy)
  Cloud Map: backend/cache/frontend     Cloud Map 미등록 (확인함)
```

green 네임스페이스에 Mesh 의 `namespaceSelector` 라벨을 붙이지 않는 것이 전부입니다.
그러면 Envoy 주입도, VirtualNode/Cloud Map 등록도 발생하지 않습니다.

green frontend 의 sigv4-proxy 는 `--host` 로 green backend 의 Lattice 도메인을 고정합니다.
따라서 **애플리케이션이 바꾸는 것은 베이스 URL 하나**(`http://localhost:8080`)이며
Host 헤더도, 서명 코드도 필요 없습니다(§4-1). 실측 확인했습니다.

부수 효과로 **`cache` 문제가 해결됩니다.** Phase 5 에서 "평문 TCP 는 Lattice 전환 불가,
클러스터 내부 통신 유지가 현실적"이라고 결론 낸 것이 blue/green 에서는 예외 처리가 아니라
기본 설계가 됩니다. green 의 cache 는 ClusterIP 로 두면 끝입니다.

### C-3. 실측 결과

진입점(ingress) 역할은 nginx 리버스 프록시로 시뮬레이션했습니다. 실제 환경에서는 ALB/NLB
타깃그룹 또는 Route 53 레코드가 이 역할을 합니다. upstream 을 blue ↔ green 으로 바꾸고
graceful reload 하는 것으로 같은 성질(양쪽 동시 정상 상태에서 스위치만 이동)을 재현했습니다.

| 구간 | 요청 수 | 결과 |
|---|---|---|
| green 구축 중 blue 경로 (2초 간격) | 47 | **200 × 47, 실패 0** |
| **blue → green 전환** (0.2초 간격) | 161 | **200 × 161, 실패 0** |
| **green → blue 롤백** (0.2초 간격) | 108 | **200 × 108, 실패 0** |

전환 명령은 `04:35:42.848` 에 시작해 `04:35:43.461` 에 끝났고, 그 구간에 떨어진 요청
(`42.958`, `43.179`, `43.403`) 이 모두 200 이었습니다.

전환이 실제로 일어났는지는 **blue backend 를 0 replica 로 축소**해 확인했습니다.
엣지는 계속 200 을 반환했고(green 서빙), blue 직접 경로는 503 이었습니다.

| 전환 방식 | 실패 구간 |
|---|---|
| in-place, Cloud Map TTL 300s | 4.5 ~ 5분 |
| in-place, Cloud Map TTL 30s | 약 36초 |
| **blue/green (네임스페이스 단위)** | **0초 / 실패 요청 0건** |

### C-4. green 쪽 인증

green 의 `IAMAuthPolicy` 는 blue 와 완전히 독립적입니다. Principal 을 green frontend 의
역할로만 지정해 3종 검증했습니다.

| 호출 주체 | 결과 |
|---|---|
| 익명 (서명 없음) | **403** |
| green frontend 신원 + 서명 | **200** |
| 다른 신원(`Invoke` 권한은 있으나 Principal 아님) + 서명 | **403** |

### C-5. 전환 스위치를 "호출 측 무변경"으로 하려면 — 커스텀 도메인 필수

호출 측 코드를 전혀 바꾸지 않고 안정된 별칭 이름(`backend.bg.internal` 등)의 CNAME 만
blue ↔ green 으로 옮기는 방식은 **Lattice 커스텀 도메인 등록 없이는 동작하지 않습니다.**

`hostAliases` 로 별칭 이름을 Lattice 서비스의 IP 에 직접 매핑해 측정했습니다.

```
# 정식 Lattice 도메인으로 서명·호출
Host: backend-demo-green-....vpc-lattice-svcs.ap-northeast-2.on.aws   → 200

# 같은 IP, 별칭 이름으로 서명·호출 (커스텀 도메인 미등록)
Host: backend.bg.internal                                             → 404 Not Found
```

원인은 **Lattice 가 Host 헤더로 서비스를 식별**하기 때문입니다. VPC 내 모든 Lattice 서비스가
같은 link-local 진입 IP 를 공유합니다.

```
$ getent ahosts backend-demo-green-....on.aws
169.254.171.0
fd00:ec2:80::a9fe:ab00
```

즉 목적지 IP 로는 서비스를 구분할 수 없고 Host 가 유일한 식별자입니다. 따라서

- 별칭 이름을 쓰려면 그 이름을 **서비스 생성 시** 커스텀 도메인으로 등록해야 합니다.
  커스텀 도메인은 **생성 후 변경 불가**이고 Service Network 내에서 유일해야 합니다.
  → 이름 체계를 마이그레이션 착수 전에 확정해야 하는 리드타임 항목입니다.
- 반대로 **엣지/프록시 계층이 Host 를 재작성할 수 있으면 커스텀 도메인이 불필요**합니다.
  nginx 는 `proxy_pass` 대상 호스트를 기본 `Host` 로 보내므로 이 조건을 자동으로 만족합니다.
  ALB→Lattice 구성에서도 Host 재작성 가능 여부를 먼저 확인하세요.

### C-6. 그 외 실측에서 걸린 것

- **`proxy_http_version 1.1` 필수.** nginx 기본값(HTTP/1.0)으로 App Mesh 백엔드에 프록시하면
  Envoy 가 **426 Upgrade Required** 를 반환합니다. 진입점을 새로 붙일 때 먼저 확인하세요.
  ```
  10.11.90.27 - - "GET / HTTP/1.1" 426 16 "-" "kube-probe/1.33"
  ```
- **진입점의 upstream 스킴을 Gateway 리스너와 맞추세요.** 초기 하네스는 green 을
  `http://`(80 리스너)로 프록시했는데, 라우트에서 http `parentRef` 를 제거하는 순간
  Lattice 80 리스너가 사라져 **000 으로 완전히 단절**됐습니다(실측).
  `https://` + `proxy_ssl_server_name on` + `proxy_ssl_name <lattice-domain>` 으로 바꾼 뒤에는
  http 리스너를 제거해도 403(서명 없음)만 남고 전송 경로는 유지됩니다.
- **진입점의 readinessProbe 를 upstream 에 연결하지 마세요.** `/` 를 프로브하면 green 에
  IAMAuthPolicy 를 켠 순간 403 → NotReady → 엔드포인트 제거로 이어져, 전송 경로 문제와
  인증 문제를 구분할 수 없게 됩니다(실측에서 000 으로 오독했습니다).
  로컬 `/healthz` 를 반환하는 location 을 두고 그것을 프로브하십시오.
- **nginx resolver 에 `ipv6=off` 를 지정하세요.** Lattice 도메인은 A(`169.254.171.0`)와
  AAAA(`fd00:ec2:80::a9fe:ab00`)를 모두 반환하는데 클러스터가 IPv4 전용이면 IPv6 를 골라
  실패합니다.
  ```
  connect() to [fd00:ec2:80::a9fe:ab00]:443 failed (101: Network is unreachable)
  ```
  변수 기반 `proxy_pass` 로 바꾸면 런타임 재해석이 되어 blue 의 Cloud Map IP 변경도 따라갑니다.
- **상태를 가진 컴포넌트.** green 의 redis 는 캐시가 비어 있습니다. 전환 직후 cold cache 로
  인한 백엔드 부하 급증을 감안하거나, 캐시를 외부로 분리해 blue/green 이 공유해야 합니다.
  이번 검증에서는 다루지 않았습니다.
- **green 의 IRSA 는 더 단순합니다.** Envoy 가 없으므로 `AWSAppMeshEnvoyAccess` /
  `AWSCloudMapDiscoverInstanceAccess` 가 불필요하고 호출 측에 `vpc-lattice-svcs:Invoke` 만
  있으면 됩니다. `eksctl create iamserviceaccount` 는 `--attach-policy-arn` 을 요구하므로
  Invoke 권한을 관리형 정책으로 만들어 부착합니다.
- **진입점이 어느 계층을 호출하는지 확인.** 검증 하네스는 엣지가 backend 를 직접 호출하도록
  했기 때문에, green 에 IAM 인증을 켜면 엣지가 403 이 됩니다. 실제 A안 구성에서는 진입점이
  웹 계층(frontend)을 호출하고 서명은 웹 계층이 하므로 진입점에 신원이 필요하지 않습니다.
  진입점이 Lattice 서비스를 직접 호출하는 구성이라면 진입점에도 SigV4 신원이 필요합니다.

### C-7. 결론

blue/green 이 가능하면 **선택의 여지 없이 blue/green 입니다.** 실패 요청이 0 이고, 롤백이
스위치 되돌리기 한 번이며, TCP 서비스 처리와 IRSA 축소가 부수적으로 해결됩니다.
비용은 전환 기간 동안 스택을 이중으로 운영하는 리소스와, 상태를 가진 컴포넌트의 설계입니다.

in-place 를 택해야 한다면 Cloud Map DNS TTL 하향(§3-2-1)을 반드시 선행하세요.

---

## 부록 D. sigv4-proxy 사이드카 — 수동 정의 vs 자동 주입 비교

두 방식을 같은 클러스터·같은 green 스택에 나란히 올려 측정했습니다.
결론부터: **자동 주입은 동작하지만 공개된 차트 기본값 그대로는 Lattice 에서 쓸 수 없습니다.**

### D-1. 비교표

| 항목 | 수동 사이드카 정의 | 어드미션 컨트롤러 자동 주입 |
|---|---|---|
| 앱 코드 변경 | 베이스 URL 하나 | 베이스 URL 하나 |
| Deployment 변경 | 컨테이너 블록 추가 | **어노테이션 6줄** |
| 프록시 포트 | 자유 (본 랩 8080) | **:8005 고정** (컨트롤러 소스 하드코딩) |
| 프록시 인자 제어 | **전부 가능** | 어노테이션이 지원하는 것만 |
| Pod 단위 신원 | 유지 | **유지** (실측 확인) |
| 추가 운영 부담 | 없음 | 컨트롤러 + MutatingWebhook |
| 클러스터 위험 | 없음 | **웹훅 기본 설정이 위험** (D-3) |
| 서비스 수가 많을 때 | 반복 작업 | 유리 |

### D-2. 실측 검증

green 스택에 `frontend`(수동)와 `frontend-autoinject`(자동)를 동시에 두고,
`IAMAuthPolicy` 가 적용된 상태에서 측정했습니다.

| 케이스 | 결과 |
|---|---|
| 수동 사이드카, `localhost:8080` | **200** |
| 자동 주입, `localhost:8005` | **200** (0.005 ~ 0.13 s) |
| 자동 주입, `localhost:8080` | **000** — 포트가 8005 이므로 연결 불가 |
| 자동 주입 + `frontend` 신원 | **200** |
| 자동 주입 + `other` 신원(Invoke 권한 보유) | **403** |
| 네임스페이스 라벨 없음 | **주입 안 됨** (컨테이너 1개) |

마지막 세 줄이 중요합니다. 자동 주입을 써도 **Pod 단위 신원이 그대로 유지**되어
`IAMAuthPolicy` 의 Principal 검증이 정상 동작합니다. mTLS 동등성이 깨지지 않습니다
(공용 egress 프록시로 합칠 때와 정반대입니다 — §4-1). 또한 네임스페이스 라벨이
주입 스위치로 동작하므로 점진적 적용이 가능합니다.

### D-3. 발견한 함정 4개

**1) 차트 기본 컨트롤러 이미지(1.0)가 어노테이션 2개를 무시합니다.**
README 에는 `upstream-url-scheme` / `unsigned-payload` 가 있지만, 차트가 쓰는 `1.0`
이미지에는 그 코드가 없습니다. 주입된 인자를 보면 누락돼 있습니다.

```
# 컨트롤러 1.0 이 주입한 인자
["--name","vpc-lattice-svcs","--region","ap-northeast-2","--host","...","--port",":8005"]
```

그 결과 프록시가 upstream 을 HTTPS 로 보내고 Lattice HTTP:80 리스너에서 502 가 됩니다.
§4-1 에 적은 함정이 자동 주입 경로에서 그대로 재현됩니다.

```
level=error msg="unable to proxy request" error="Get \"https://backend-demo-green-....on.aws/\":
  read tcp ...->169.254.171.0:443: read: connection reset by peer"
```

master 빌드로 교체하면 어노테이션이 반영됩니다.

```
["--name","vpc-lattice-svcs","--region","ap-northeast-2","--host","...",
 "--port",":8005","--unsigned-payload","--upstream-url-scheme","http"]     → 200
```

`latest` 태그는 움직이므로 **digest 로 고정**하세요(`.env` 의 `SIGV4_INJECT_CONTROLLER_IMAGE`).

**2) 프록시 포트가 `:8005` 로 하드코딩되어 있습니다.** 컨트롤러가 인자를 조립할 때 고정값이며
어노테이션으로 바꿀 수 없습니다.

```go
sidecarArgs := []string{"--name", name, "--region", region, "--host", host, "--port", ":8005", ...}
```

수동 사이드카와 포트 규약이 달라지므로 혼용하면 앱 설정이 갈립니다. 자동 주입으로
표준화하려면 조직 규약을 8005 로 맞추는 편이 낫습니다.

**3) 웹훅 기본 설정이 클러스터 전체를 위험에 노출합니다.** 차트가 만드는
`MutatingWebhookConfiguration` 은

- `failurePolicy` 미지정 → 쿠버네티스 기본값 **`Fail`**
- `namespaceSelector` / `objectSelector` 없음 → **클러스터 전체 Pod CREATE** 를 가로챔

둘이 겹치면 컨트롤러가 죽는 순간 클러스터 어디에서도 Pod 을 만들 수 없고, 컨트롤러 자신의
Pod 도 생성되지 못해 복구가 어려워집니다. `sigv4-inject/install-controller.sh` 가 보정합니다.

```yaml
failurePolicy: Ignore
namespaceSelector:
  matchLabels:
    sigv4-proxy-injection: enabled
admissionReviewVersions: [v1, v1beta1]   # 차트는 v1beta1 만 지정
```

또한 웹훅 설정을 **컨트롤러가 Ready 된 뒤에** 적용하도록 순서를 분리했습니다.

**패치가 조용히 미적용되는 것을 막아야 합니다.** 앵커 문자열 치환으로 패치하므로 차트
구조가 바뀌면 패치가 누락되고 `failurePolicy` 가 기본값 `Fail` 로 돌아갑니다.
`install-controller.sh` 는 (1) 앵커 미발견 시 즉시 실패, (2) 치환 결과에 필수 필드가
들어갔는지 확인, (3) apply 후 **클러스터에 반영된 실제 값**을 다시 읽어 검증합니다.
세 단계 중 하나라도 실패하면 스크립트가 중단됩니다.

### D-3-1. `failurePolicy: Ignore` 의 대가 — 무성 열화 (실측)

`Ignore` 는 데드락을 막지만 반대 방향의 실패 모드를 만듭니다.
**컨트롤러가 죽은 동안 만들어진 Pod 는 사이드카 없이 조용히 Ready 가 됩니다.**

컨트롤러를 0 replica 로 내리고 주입 어노테이션이 붙은 Pod 를 만들어 확인했습니다.

```
$ kubectl -n sigv4-inject scale deploy/... --replicas=0
$ kubectl apply -f <inject 어노테이션이 붙은 Pod>
pod/silent-degrade-test created
condition met                      ← 정상적으로 Ready

$ kubectl get pod silent-degrade-test -o jsonpath=...
phase=Running  containers=[app ]  injectedStatus=<빈 값>

$ kubectl exec silent-degrade-test -c app -- curl http://localhost:8005/
000                                ← 프록시가 없으므로 호출 실패
```

**경고도 이벤트도 남지 않습니다.** Pod 는 Ready 이고 애플리케이션만 실패합니다.
런타임에 처음 알게 되는 유형의 장애입니다.

탐지 근거는 컨트롤러가 주입 성공 시 붙이는 어노테이션입니다.

```
sidecar.aws.signing-proxy/status: injected
```

즉 **주입을 요청했는데 `status` 가 `injected` 가 아닌 Pod** 가 누락 Pod 입니다.
`sigv4-inject/check-injection.sh` 가 이 질의를 수행하고 누락이 있으면 exit 1 을 냅니다.

```bash
bash sigv4-inject/check-injection.sh              # 전체
bash sigv4-inject/check-injection.sh demo-green   # 특정 네임스페이스
```

운영 시 최소한 다음 세 가지를 갖추십시오.

1. 위 질의를 주기적으로 실행해 결과가 비어 있지 않으면 알람
2. 컨트롤러 Deployment 의 `availableReplicas` 를 별도 모니터링 (0 이면 즉시 알람)
3. 배포 파이프라인의 롤아웃 직후 게이트로 사용 — 누락 Pod 가 있으면 배포 실패 처리

`Fail` 로 두면 이 열화는 없어지지만 클러스터 전체 Pod 생성이 컨트롤러 가용성에 묶입니다.
**어느 쪽을 택하든 대가가 있으므로 의식적으로 결정하고 탐지 수단을 함께 두어야 합니다.**

**4) 릴리스 이름이 길면 Service 생성이 실패합니다.**

```
The Service "sigv4-inject-aws-sigv4-proxy-admission-controller-webhook-service" is invalid:
  metadata.name: must be no more than 63 characters
```

`fullnameOverride` 로 짧게 고정해야 합니다.

### D-4. 권장

- 서비스가 소수라면 **수동 사이드카**로 충분합니다. 인자를 완전히 제어할 수 있고 추가
  컨트롤 플레인 구성요소가 없습니다. 본 랩의 기본 템플릿이 이 방식입니다.
- 서비스가 많아 반복 작업이 부담이면 **자동 주입**이 유리합니다. 단 위 함정 4개를 모두
  처리해야 하고, 컨트롤러가 소규모 프로젝트라는 점을 감안해 이미지를 digest 로 고정하고
  자체 빌드 경로를 확보해 두는 편이 안전합니다.
- 조직에 Kyverno 등 범용 정책 엔진이 이미 있다면 mutate 규칙으로 주입하는 편이 의존성이
  적고 인자를 자유롭게 제어할 수 있습니다. 본 검증에서는 다루지 않았습니다.

---

## 종합 — 마이그레이션 체크리스트

### 사전 준비 (리드타임 있음)

- [ ] 전송 암호화 요구 확인 — HTTPS 리스너는 **ACM 없이도** 관리형 인증서로 가능(§4-1-1).
      **커스텀 도메인을 쓸 때만** ACM 인증서 준비가 리드타임 항목
- [ ] Pod별 IAM Role 설계 (IRSA 또는 Pod Identity) — 기존 mTLS 신원 체계와 1:1 매핑
- [ ] **Cloud Map DNS TTL 하향** (300s → 15~30s)
- [ ] Lattice prefix list(IPv4 + **IPv6**) → 클러스터 SG 인바운드 허용
- [ ] 프라이빗 서브넷 환경이면 VPC 엔드포인트 SG에 클러스터 SG 443 허용
- [ ] TCP/비HTTP 서비스 목록화 및 처리 방침 결정
- [ ] AS-IS 레이턴시·성공률 기준선 수치 확보

### 전환

- [ ] Gateway API CRD **experimental 채널** 설치 (`standard` 에는 TLSRoute 없음)
- [ ] Gateway API Controller 설치, **GatewayClass 수동 생성**
- [ ] Gateway 는 단일 파일(`01-gateway.yaml`)에서만 정의 — 라우트 파일이 리스너를 덮어쓰지 않게
- [ ] HTTPRoute/TargetGroupPolicy 변환, Target Group HEALTHY 확인
- [ ] 병행 운영 상태에서 양 경로 200 확인 (롤백 가능 구간)
- [ ] blue/green 우선. in-place면 점검 시간대 + TTL 하향 선행
- [ ] sigv4-proxy 투입 (`--upstream-url-scheme` 확인)
- [ ] frontend 역할에 `vpc-lattice-svcs:Invoke` 부여 (`scripts/grant-lattice-invoke.sh`)
- [ ] IAMAuthPolicy 적용 → 익명 403 / 타 신원 403 / 정상 200 3종 검증
- [ ] App Mesh 리소스 및 컨트롤러 제거

### 일정

App Mesh EOL이 **2026-09-30**입니다. 본 문서 작성 시점(2026-08-21) 기준 약 6주 남았습니다.
서비스별 순차 전환 기간을 감안하면 즉시 착수해야 하는 일정입니다.
HTTPS 리스너에 ACM 이 불필요하므로(§4-1-1), 커스텀 도메인을 포기하면 리드타임 항목이 사라집니다.

---

## 실측 요약

| 구간 | 1차 (2026-08-20) | 2차 재검증 (2026-08-21) | 비고 |
|---|---|---|---|
| App Mesh (Envoy 경유) | 3.4 ~ 6.4 ms | 3.4 ~ 7.6 ms | 기준선 |
| Lattice (사이드카 유지, 병행) | 4.1 ~ 10.2 ms | 7.7 ~ 19.3 ms | 1차의 첫 요청 1.03 s 는 **재현되지 않음**(19.3 ms) |
| Lattice (사이드카 제거 후) | 5.7 ~ 9.2 ms | 7.1 ~ 9.9 ms | |
| Lattice + SigV4 서명 | 4.7 ~ 42 ms | 4.4 ~ 90.8 ms | 첫 요청에 서명 초기화 비용 집중 |
| Cloud Map 직결 (Envoy 제거 후) | 3.5 ~ 8.0 ms | 2.4 ~ 9.2 ms | |
| **DNS stale 실패 구간** | **4.5 ~ 5분** (TTL 300) | **약 36초** (TTL 30) | §3-2-1 |
| **blue/green 전환 실패 요청** | — | **0건** (269 요청) | 부록 C |

지연은 동급이며 사이드카 리소스가 사라지는 이득이 있습니다.
Lattice 경로가 App Mesh 대비 수 ms 높지만 두 차례 측정 모두 한 자릿수 ms 범위입니다.

첫 요청 지연은 재현성이 낮습니다. 1차에서 1.03초가 나왔으나 2차에서는 19.3 ms 였습니다.
"첫 요청이 느릴 수 있다" 정도로만 대비하고, 고정 수치로 SLO 를 설계하지 마세요.

실질 리스크는 지연이 아니라 **DNS 전환 구간**입니다. TTL 하향으로 30초대까지 줄일 수 있고,
blue/green 이면 0 입니다(부록 C). 커스텀 도메인을 쓰는 경우에만 ACM 리드타임이 추가됩니다.

## 파일 구성

매니페스트는 모두 `*.yaml.tpl` 템플릿이며 환경 의존값은 `.env` 에서 주입됩니다.
`bash scripts/render.sh` 로 `rendered/` 에 실제 매니페스트를 생성한 뒤 적용합니다.
아래 문서 본문의 예시는 이 랩의 렌더링 결과값(`061525506239` / `ap-northeast-2`) 기준입니다.

```
Appmesh-migration/
├── MIGRATION-GUIDE.md                 # 본 문서
├── README.md                          # 실행 런북
├── .env.example                       # 환경값 템플릿 (커밋 대상)
├── .env                               # 실제 값 (gitignore)
├── CLAUDE.md / CHANGELOG.md           # 프로젝트 컨텍스트 / 변경 이력
├── scripts/
│   ├── env.sh                         # .env 로딩 + 필수값 검증 (ENV_FILE 로 다중 환경)
│   ├── render.sh                      # *.yaml.tpl → rendered/
│   ├── grant-lattice-invoke.sh        # Phase 4 선행 IAM 권한 (기본 dry-run)
│   ├── migrate.sh                     # Phase 3-BG 오케스트레이션 (기본 dry-run)
│   ├── rollback.sh                    # 원복 — green 전체 철거 (기본 dry-run)
│   ├── migration-dashboard.sh         # 전환 상태 시각화 (읽기 전용)
│   ├── measure-cutover.sh             # 무중단 전환 측정 (요청 수·간격 인자화)
│   ├── setup.sh                       # 신규 개발자 셋업
│   └── install-hooks.sh               # git hooks 설치
├── cluster.yaml.tpl                   # eksctl (프라이빗 노드)
├── appmesh/                           # AS-IS
│   ├── install-controller.sh
│   ├── create-irsa.sh                 # 데모 앱 Pod별 IRSA
│   ├── 00-mesh.yaml.tpl
│   ├── 01-backend-http.yaml.tpl       # HTTP + Cloud Map
│   ├── 02-cache-tcp.yaml.tpl          # TCP + Cloud Map
│   └── 03-frontend.yaml.tpl
├── lattice/                           # TO-BE — 번호 = 적용 순서
│   ├── install-controller.sh
│   ├── 00-gatewayclass.yaml.tpl       # 차트가 안 만들어줌
│   ├── 01-gateway.yaml.tpl            # Gateway 단일 정의 (http:80 / https:443 / tls:8443)
│   ├── 02-backend-route.yaml.tpl      # HTTPRoute + TargetGroupPolicy
│   ├── 03-frontend-sigv4.yaml.tpl     # Phase 3 — sigv4-proxy 사이드카
│   ├── 04-iamauthpolicy.yaml.tpl      # Phase 4 — mTLS 대체 인가
│   ├── 05-cache-tlsroute.yaml.tpl     # Phase 5 — TCP 전환 시도
│   └── 06-tls-passthrough-control.yaml.tpl  # Phase 5 대조군
├── bluegreen/                         # blue/green 전환 (부록 C)
│   ├── create-green-irsa.sh           # green frontend IRSA + Invoke 관리형 정책
│   ├── switch-edge.sh                 # 진입점 blue ↔ green 전환
│   ├── 00-namespace.yaml.tpl          # green ns (Mesh 라벨 없음)
│   ├── 01-backend.yaml.tpl            # 사이드카 없는 backend
│   ├── 02-cache.yaml.tpl              # ClusterIP redis (Lattice 미사용)
│   ├── 03-backend-route.yaml.tpl      # green HTTPRoute + TargetGroupPolicy
│   ├── 04-frontend.yaml.tpl           # sigv4-proxy, 엔드포인트를 스펙에 고정
│   ├── 05-iamauthpolicy.yaml.tpl      # green 전용 인가
│   ├── 06-edge.yaml.tpl               # 진입점 시뮬레이터 (테스트 하네스)
│   ├── 07-backend-tls.yaml.tpl        # Lattice→Pod 재암호화 (end-to-end 암호화)
│   └── create-backend-tls-cert.sh     # 재암호화용 자체 서명 인증서 Secret
├── sigv4-inject/                      # 사이드카 자동 주입 (부록 D)
│   ├── install-controller.sh          # 어드미션 컨트롤러 (웹훅 안전장치 포함)
│   ├── check-injection.sh             # 주입 누락 탐지 (failurePolicy=Ignore 대비)
│   └── frontend-autoinject.yaml.tpl   # 어노테이션 기반 주입 예시
├── docs/                              # architecture, migration-procedure, ADR, runbook, reference
├── tests/                             # 하네스 테스트 (bash tests/run-all.sh)
└── rendered/                          # 생성물 (gitignore)
```
