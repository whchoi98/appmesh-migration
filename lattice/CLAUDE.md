# lattice Module (TO-BE)

## Role
VPC Lattice + Gateway API 기반 목적지 스택. 파일 번호 = 적용 순서(= Phase 순서).
in-place 경로용 템플릿(03)과 Phase 5 실험(05/06)을 포함한다.

## Key Files
- `00-gatewayclass.yaml.tpl` — Helm 차트가 만들지 않음, 누락 시 Gateway 미프로그램 (필수)
- `01-gateway.yaml.tpl` — **Gateway 유일 정의**: http:80 / https:443(Terminate, ACM 불필요) / tls:8443(Passthrough)
- `02-backend-route.yaml.tpl` — HTTPRoute(http+https parentRefs) + TargetGroupPolicy
- `03-frontend-sigv4.yaml.tpl` — in-place 경로 전용. blue/green 설계에서는 **적용하지 않음**
  (렌더 산출물에 플레이스홀더가 남는 것이 정상)
- `04-iamauthpolicy.yaml.tpl` — mTLS 대체 인가 (Principal=frontend IRSA, SourceVpc 조건)
- `05-cache-tlsroute.yaml.tpl` / `06-tls-passthrough-control.yaml.tpl` — Phase 5 실험 + 대조군
- `install-controller.sh` — Gateway API CRD(experimental 필수) + 컨트롤러 + prefix list SG

## Rules
- Gateway 를 다른 파일에서 재정의하지 말 것 — 리스너가 소실된다
- 리스너 포트는 사실상 불변 — 변경 시 HTTPRoute parentRef 를 떼었다 다시 붙여야 재생성
- sigv4-proxy `--upstream-url-scheme` 은 대상 리스너와 반드시 일치 (불일치 시 서명 성공 + 502)
- TLSRoute 는 experimental 채널 전용 — standard 채널이면 'no matches for kind TLSRoute'
