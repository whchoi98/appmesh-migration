#!/usr/bin/env bash
# blue/green 마이그레이션 오케스트레이션 — README 'Phase 3-BG' 1~7단계 자동화
#
#   bash scripts/migrate.sh                      # 계획만 출력 (기본, 변경 없음)
#   bash scripts/migrate.sh --apply              # 실행 (완료된 단계는 SKIP)
#   bash scripts/migrate.sh --apply --from 5     # 5단계부터
#   bash scripts/migrate.sh --apply --only 8     # 8단계만
#   bash scripts/migrate.sh --apply --with-auth --with-tls
#
# 단계 (README Phase 3-BG 와 동일한 순서):
#    1 precheck  전제 조건 점검 (읽기 전용)
#    2 render    렌더링 (scripts/render.sh)
#    3 irsa      green frontend IRSA (bluegreen/create-green-irsa.sh)
#    4 stack     Gateway + green 스택(00~03) 적용, Route 도메인 확정 대기
#    5 frontend  재렌더링 → green frontend(04) 배포 (플레이스홀더 가드)
#    6 verify    green 단독 검증 + blue 무영향 확인 (읽기 전용)
#    7 edge      진입점 하네스(06) 배포
#    8 switch    진입점 전환 blue → green (bluegreen/switch-edge.sh)
#    9 auth      (--with-auth) IAMAuthPolicy(05). 엣지 하네스는 서명이 없어 403이 됩니다
#   10 tls       (--with-tls) Lattice→Pod 재암호화(07) + 검증
#
# 원복(전체 철거)      : bash scripts/rollback.sh
# 즉시 트래픽 롤백만    : bash bluegreen/switch-edge.sh blue
# 상태 시각화          : bash scripts/migration-dashboard.sh
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

R="$PROJECT_ROOT/rendered"

APPLY=0 FROM=1 ONLY=0 WITH_AUTH=0 WITH_TLS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)     APPLY=1 ;;
    --from)      FROM="${2:?--from 뒤에 단계 번호가 필요합니다}"; shift ;;
    --only)      ONLY="${2:?--only 뒤에 단계 번호가 필요합니다}"; shift ;;
    --with-auth) WITH_AUTH=1 ;;
    --with-tls)  WITH_TLS=1 ;;
    -h|--help)   sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션: $1 (--help 참조)" >&2; exit 1 ;;
  esac
  shift
done
if [ -t 1 ]; then
  C_OK=$'\033[1;32m' C_WARN=$'\033[1;33m' C_ERR=$'\033[1;31m' C_DIM=$'\033[2m' C_B=$'\033[1m' C_R=$'\033[0m'
else
  C_OK='' C_WARN='' C_ERR='' C_DIM='' C_B='' C_R=''
fi
ok()   { echo "${C_OK}[ OK ]${C_R} $*"; }
warn() { echo "${C_WARN}[경고]${C_R} $*" >&2; }
die()  { echo "${C_ERR}[실패]${C_R} $*" >&2; exit 1; }

# 단계 번호 검증 — 비정수/범위 밖 값은 test 의 exit 2 가 || continue 로 삼켜져
# '전 단계 스킵 후 성공 보고' 또는 '의도치 않은 전체 실행'이 되므로 여기서 차단한다.
case "$FROM" in ''|*[!0-9]*) die "--from 은 1~10 정수여야 합니다: '$FROM'" ;; esac
{ [ "$FROM" -ge 1 ] && [ "$FROM" -le 10 ]; } || die "--from 범위(1~10) 초과: $FROM"
case "$ONLY" in *[!0-9]*) die "--only 는 1~10 정수여야 합니다: '$ONLY'" ;; esac
if [ "$ONLY" -ne 0 ]; then
  { [ "$ONLY" -ge 1 ] && [ "$ONLY" -le 10 ]; } || die "--only 범위(1~10) 초과: $ONLY"
fi
# --only/--from 으로 선택 단계(9/10)를 직접 지정하면 실행 의도로 간주해 플래그를 켠다
[ "$ONLY" -eq 9 ]  && WITH_AUTH=1
[ "$ONLY" -eq 10 ] && WITH_TLS=1
[ "$FROM" -eq 9 ]  && WITH_AUTH=1
[ "$FROM" -eq 10 ] && WITH_TLS=1

k()  { kubectl --request-timeout=15s "$@"; }
kq() { kubectl --request-timeout=15s "$@" 2>/dev/null; }

# rendered 산출물에 자동조회 실패 플레이스홀더가 남은 채 apply 되는 사고 방지
guard_no_placeholder() {
  local f="$1"
  grep -qE 'NOT_RESOLVED_YET' "$f" || return 0
  echo "${C_ERR}[실패]${C_R} $f 에 미확정 플레이스홀더가 있습니다:" >&2
  grep -nE 'NOT_RESOLVED_YET' "$f" >&2
  echo "       선행 리소스 생성 후 'bash scripts/render.sh' 로 재렌더링하세요." >&2
  exit 1
}

# cond 명령이 성공할 때까지 5초 간격 대기
wait_for() {
  local desc="$1" timeout="$2" waited=0; shift 2
  until "$@" >/dev/null 2>&1; do
    [ "$waited" -ge "$timeout" ] && die "대기 초과(${timeout}s): $desc"
    sleep 5; waited=$((waited + 5))
  done
}

# 컨테이너 안에서 curl 을 실행해 HTTP 코드만 얻는다.
# sh -c 를 쓰는 이유: $BACKEND_URL 등은 컨테이너 env 라서 로컬 셸에서 확장하면 빈 값이 된다.
http_code_in() {
  local ns="$1" target="$2" container="$3" url_expr="$4"
  kq -n "$ns" exec "$target" -c "$container" -- \
    sh -c "curl -s -m 8 -o /dev/null -w '%{http_code}' ${url_expr}" || true
}

# 현재 edge upstream 이 어느 쪽인지 (blue / green / none / unknown)
# pod 선택은 env.sh 의 resolve_edge_pod (Terminating 제외, 최신 생성 우선)
edge_color() {
  local pod conf
  pod="$(resolve_edge_pod)" || { echo none; return 0; }
  conf="$(kq -n bg-edge exec "$pod" -c nginx -- cat /etc/nginx/conf.d/default.conf)" || { echo unknown; return 0; }
  case "$conf" in
    *"proxy_pass https://"*) echo green ;;
    *"proxy_pass http://"*)  echo blue ;;
    *)                       echo unknown ;;
  esac
}

edge_is_green() { [ "$(edge_color)" = green ]; }

# 전환 실패 시 진입점을 blue 로 자동 복귀 (트래픽 단절 방치 방지)
rollback_edge_blue() {
  warn "edge 를 blue 로 자동 복귀합니다"
  bash "$PROJECT_ROOT/bluegreen/switch-edge.sh" blue \
    || warn "자동 복귀 실패 — 수동 실행: bash bluegreen/switch-edge.sh blue"
}

# edge pod 의 seed green.conf 에 도메인이 반영됐는지 — pod 를 매 시도마다
# 다시 조회해 대기 중 pod 교체(rolling update)에도 오탐하지 않는다.
green_conf_synced() {
  local dom="$1" pod
  pod="$(resolve_edge_pod)" || return 1
  kq -n bg-edge exec "$pod" -c nginx -- grep -qF "$dom" /seed/green.conf
}

# 무서명 요청이 403 인지 (IAMAuthPolicy 반영 확인용) — sigv4-proxy 를 우회해
# green frontend app 컨테이너에서 Lattice 도메인으로 직접 호출한다.
unsigned_is_403() {
  local dom="$1" code
  code="$(kq -n "$GREEN_NAMESPACE" exec deploy/frontend -c app -- \
    curl -sk -m 8 -o /dev/null -w '%{http_code}' "https://${dom}/" || true)"
  [ "$code" = 403 ]
}

STEP_NAMES=(precheck render irsa stack frontend verify edge switch auth tls)
STEP_DESCS=(
  "전제 조건 점검 (읽기 전용)"
  "렌더링 (scripts/render.sh)"
  "green frontend IRSA 생성"
  "Gateway + green 스택(00~03) 적용, Route 도메인 대기"
  "재렌더링 → green frontend(04) 배포"
  "green 단독 검증 + blue 무영향 확인 (읽기 전용)"
  "진입점 하네스(06-edge) 배포"
  "진입점 전환 blue → green"
  "IAMAuthPolicy(05) — mTLS 대체 인가 [--with-auth]"
  "Lattice→Pod 재암호화(07) + 검증 [--with-tls]"
)

# 각 단계의 현재 상태: done(완료 감지) / todo(수행 필요) / run(항상 수행)
step_status() {
  case "$1" in
    1|2|6) echo run ;;
    3)  resolve_sa_role_arn "$GREEN_NAMESPACE" frontend >/dev/null \
          && echo done || echo todo ;;
    4)  { resolve_httproute_domain "$GREEN_NAMESPACE" backend >/dev/null \
          && kq -n "$GREEN_NAMESPACE" get deploy backend >/dev/null; } \
          && echo done || echo todo ;;
    5)  # deploy 존재 + sigv4 --host 가 현재 Route 도메인과 일치해야 완료
        # (Route 재생성으로 도메인이 바뀌면 재배포가 필요하므로 todo 로 되돌린다)
        local _dom5=""
        _dom5="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend)" || _dom5=""
        if ! kq -n "$GREEN_NAMESPACE" get deploy frontend >/dev/null; then
          echo todo
        elif [ -n "$_dom5" ] && ! kq -n "$GREEN_NAMESPACE" get deploy frontend \
            -o jsonpath='{.spec.template.spec.containers[*].args}' | grep -qF "$_dom5"; then
          echo todo
        else
          echo done
        fi ;;
    7)  kq -n bg-edge get deploy edge >/dev/null \
          && echo done || echo todo ;;
    8)  [ "$(edge_color)" = green ] && echo done || echo todo ;;
    9)  kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-auth >/dev/null \
          && echo done || echo todo ;;
    10) # 1차 apply 만 끝난 중간 상태(클라이언트 --host 가 플레이스홀더)를 완료로 오판하지 않도록
        # 도메인 확정 + 클라이언트 args 에 플레이스홀더 부재까지 요구한다
        if kq -n "$GREEN_NAMESPACE" get deploy backend-tls >/dev/null \
          && kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-tls-auth >/dev/null \
          && resolve_httproute_domain "$GREEN_NAMESPACE" backend-tls >/dev/null \
          && ! kq -n "$GREEN_NAMESPACE" get deploy backend-tls-client \
               -o jsonpath='{.spec.template.spec.containers[*].args}' | grep -q NOT_RESOLVED; then
          echo done
        else
          echo todo
        fi ;;
  esac
}

run_1() {
  kq get ns "$APP_NAMESPACE" >/dev/null \
    || die "클러스터 접근 불가 또는 '$APP_NAMESPACE' 네임스페이스 없음 — kubeconfig 를 확인하세요"
  kq -n "$LATTICE_SYSTEM_NAMESPACE" get deploy -o name | grep -q . \
    || die "Gateway API Controller 미설치 — 먼저 'bash lattice/install-controller.sh' 를 실행하세요"
  if kq get gatewayclass "$GATEWAY_CLASS_NAME" >/dev/null; then
    ok "GatewayClass $GATEWAY_CLASS_NAME 존재"
  else
    warn "GatewayClass 없음 — 4단계(stack)에서 적용됩니다"
  fi
  local blue_running
  blue_running="$(kq -n "$APP_NAMESPACE" get pods --no-headers 2>/dev/null | grep -c Running || true)"
  echo "  blue($APP_NAMESPACE) Running pod: ${blue_running:-0}개 — blue/green 은 demo 를 건드리지 않습니다"
  ok "사전 점검 통과"
}

run_2() { bash "$PROJECT_ROOT/scripts/render.sh"; }

run_3() { bash "$PROJECT_ROOT/bluegreen/create-green-irsa.sh"; }

run_4() {
  k apply -f "$R/lattice/00-gatewayclass.yaml"
  k apply -f "$R/lattice/01-gateway.yaml"
  local f
  for f in 00-namespace 01-backend 02-cache 03-backend-route; do
    k apply -f "$R/bluegreen/$f.yaml"
  done
  echo "Gateway PROGRAMMED 대기(최대 300s)..."
  # wait/rollout 은 watch 스트림이라 --request-timeout(k 래퍼)을 붙이지 않는다 — 자체 --timeout 이 상한
  kubectl -n "$LATTICE_SYSTEM_NAMESPACE" wait --for=condition=Programmed \
    "gateway/$SERVICE_NETWORK_NAME" --timeout=300s
  echo "HTTPRoute backend 에 Lattice 도메인 할당 대기(최대 300s)..."
  wait_for "HTTPRoute/backend 도메인 할당" 300 \
    resolve_httproute_domain "$GREEN_NAMESPACE" backend
  ok "green Lattice 도메인: $(resolve_httproute_domain "$GREEN_NAMESPACE" backend)"
}

run_5() {
  bash "$PROJECT_ROOT/scripts/render.sh"   # GREEN_BACKEND_ENDPOINT 자동 반영
  guard_no_placeholder "$R/bluegreen/04-frontend.yaml"
  k apply -f "$R/bluegreen/04-frontend.yaml"
  kubectl -n "$GREEN_NAMESPACE" rollout status deploy/frontend --timeout=300s
}

run_6() {
  # Route 생성 직후에는 Lattice 서비스/타겟이 아직 프로비저닝 중이라 일시적으로
  # connection reset(502)이 난다(실측: 생성 ~1분 내 502 → 이후 200). 단발 판정 대신 폴링.
  local code="" waited=0
  echo "green 경로 검증 — Lattice 프로비저닝 지연을 고려해 최대 120s 재시도..."
  while [ "$waited" -lt 120 ]; do
    code="$(http_code_in "$GREEN_NAMESPACE" deploy/frontend app '"$BACKEND_URL/"')"
    [ "$code" = 200 ] && break
    sleep 5; waited=$((waited + 5))
  done
  [ "$code" = 200 ] || die "green 검증 실패 (HTTP ${code:-없음}, ${waited}s 재시도) — 프록시 로그: kubectl -n $GREEN_NAMESPACE logs deploy/frontend -c sigv4-proxy"
  ok "green: frontend → sigv4-proxy → Lattice → backend 200 (${waited}s 후 안정)"
  if kq -n "$APP_NAMESPACE" get deploy frontend >/dev/null; then
    code="$(http_code_in "$APP_NAMESPACE" deploy/frontend app "http://backend.${CLOUDMAP_NAMESPACE}/")"
    if [ "$code" = 200 ]; then
      ok "blue 무영향: demo 경로 200"
    else
      warn "blue 경로 HTTP ${code:-없음} — demo 상태를 확인하세요 (green 작업과는 무관)"
    fi
  else
    warn "demo/frontend 미존재 — blue 무영향 확인 생략"
  fi
}

run_7() {
  guard_no_placeholder "$R/bluegreen/06-edge.yaml"
  # 재적용으로 pod 가 교체되면 기동 커맨드가 seed 의 default.conf(=blue)를 복사해
  # green 전환 상태가 소리 없이 초기화되므로, 적용 전 색을 기억해 뒀다 복원한다.
  local prev code
  prev="$(edge_color)"
  k apply -f "$R/bluegreen/06-edge.yaml"
  kubectl -n bg-edge rollout status deploy/edge --timeout=180s
  if [ "$prev" = green ] && ! edge_is_green; then
    warn "edge 재적용으로 전환 상태가 초기화됨 — green 으로 재전환합니다"
    bash "$PROJECT_ROOT/bluegreen/switch-edge.sh" green
    wait_for "edge upstream green 재반영" 60 edge_is_green
  fi
  code="$(http_code_in bg-edge deploy/edge nginx "http://localhost/healthz")"
  [ "$code" = 200 ] || die "edge /healthz 실패 (HTTP ${code:-없음})"
  ok "edge 준비 완료 (현재 upstream: $(edge_color))"
  echo "  참고: 기존 edge 의 ConfigMap 을 변경한 재적용이면 반영에 kubelet 동기화(~1분)가 걸립니다."
}

run_8() {
  local expected pod code
  # 전환 전 gate 1 — green 경로 자체가 살아있는지 (--only 8 로 진입해도 blue 를 지킨다)
  code="$(http_code_in "$GREEN_NAMESPACE" deploy/frontend app '"$BACKEND_URL/"')"
  [ "$code" = 200 ] || die "green 사전 검증 실패 (HTTP ${code:-없음}) — 전환하지 않고 blue 를 유지합니다"
  # 전환 전 gate 2 — edge pod 의 seed green.conf 가 현재 Lattice 도메인을 담고 있는지
  # (ConfigMap 재적용 후 kubelet 동기화 ~1분 지연, 또는 Route 재생성 후 미갱신이면 죽은 도메인으로 전환된다)
  expected="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend)" \
    || die "HTTPRoute/backend 도메인 미확정 — 4단계(stack)를 먼저 완료하세요"
  pod="$(resolve_edge_pod)" || die "실행 중인 edge pod 없음 — 7단계(edge)를 먼저 완료하세요"
  echo "edge seed 설정의 도메인 동기화 대기(최대 120s)..."
  wait_for "edge green.conf 도메인 동기화" 120 green_conf_synced "$expected"

  bash "$PROJECT_ROOT/bluegreen/switch-edge.sh" green
  # 200 은 blue 경로도 반환하므로 색상 자체를 먼저 재검증한다
  wait_for "edge upstream green 반영" 60 edge_is_green

  code="$(http_code_in bg-edge deploy/edge nginx "http://localhost/")"
  case "$code" in
    200) ok "전환 완료 — edge → green 200" ;;
    403)
      if kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-auth >/dev/null; then
        warn "edge → green 403: IAMAuthPolicy 적용 상태 (하네스는 서명 없음 — 문서화된 제약)"
      else
        rollback_edge_blue
        die "edge → green 403 인데 backend-auth IAMAuthPolicy 가 없습니다 — 서비스 네트워크/AWS 측 auth 설정을 확인하세요 (blue 복귀됨)"
      fi ;;
    *)
      rollback_edge_blue
      die "전환 후 edge → green HTTP ${code:-없음} — green 경로 검증 실패로 blue 복귀됨" ;;
  esac
}

run_9() {
  warn "IAMAuthPolicy 적용 후 edge 하네스(서명 없음)는 403 이 됩니다 — README Phase 3-BG 주의 참조"
  guard_no_placeholder "$R/bluegreen/05-iamauthpolicy.yaml"
  k apply -f "$R/bluegreen/05-iamauthpolicy.yaml"
  # kubectl apply 는 CR 저장 즉시 반환되고 authType NONE→AWS_IAM 전환은 비동기이므로,
  # '무서명 403' 이 실측될 때까지 기다려야 인가가 실제로 강제됐다고 말할 수 있다.
  local dom code
  dom="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend)" \
    || die "HTTPRoute/backend 도메인 미확정 — 4단계(stack)를 먼저 완료하세요"
  echo "정책 반영 대기 — 무서명 요청이 403 이 될 때까지(최대 180s)..."
  wait_for "IAMAuthPolicy 반영(무서명 403)" 180 unsigned_is_403 "$dom"
  ok "무서명 직접 호출 403 — 인가 강제 확인"
  code="$(http_code_in "$GREEN_NAMESPACE" deploy/frontend app '"$BACKEND_URL/"')"
  [ "$code" = 200 ] || die "인증 적용 후 서명 경로 검증 실패 (HTTP ${code:-없음}) — Principal/Invoke 권한을 확인하세요"
  ok "서명 경로(green frontend) 200 — mTLS 동등 인가 동작 (무서명 403 / 서명 200)"
  # 정책 반영은 경로/커넥션별로 지연된다(실측: 직접 호출 403 수렴 후에도 edge 는
  # 수십 초간 200). 순간값을 찍지 말고 수렴할 때까지 짧게 폴링한다.
  if [ "$(edge_color)" = green ]; then
    echo "  edge(무서명) 경로의 403 수렴 확인(최대 60s — 반영은 경로별로 지연될 수 있음)..."
    local waited=0
    code=""
    while [ "$waited" -lt 60 ]; do
      code="$(http_code_in bg-edge deploy/edge nginx "http://localhost/")"
      [ "$code" = 403 ] && break
      sleep 5; waited=$((waited + 5))
    done
    if [ "$code" = 403 ]; then
      echo "  edge(무서명) → 403 (정상 — 서비스 단위 인가 작동, ${waited}s 후 수렴)"
    else
      warn "edge(무서명) → HTTP ${code:-없음} — 60s 내 403 미수렴. 전파 지연일 수 있으니 잠시 후 재확인하세요"
    fi
  fi
}

run_10() {
  bash "$PROJECT_ROOT/bluegreen/create-backend-tls-cert.sh"
  # 1차 적용은 Route 생성이 목적 — 검증 클라이언트의 URL 은 아직 플레이스홀더일 수 있음(README 절차와 동일).
  # 단, 허용되는 플레이스홀더는 TLS 도메인뿐이다. IAMAuthPolicy Principal 등이 미확정이면
  # 잘못된 정책이 적용되므로 차단한다 (예: IRSA 생성 전 --only 10 실행).
  # 줄 단위 예외는 한 줄에 두 플레이스홀더가 공존하면 뚫리므로 토큰 단위로 제거 후 검사
  if sed 's/GREEN_TLS_ENDPOINT_NOT_RESOLVED_YET//g' "$R/bluegreen/07-backend-tls.yaml" \
      | grep -qE 'NOT_RESOLVED_YET'; then
    grep -nE 'NOT_RESOLVED_YET' "$R/bluegreen/07-backend-tls.yaml" >&2
    die "07 에 TLS 도메인 외 미확정 플레이스홀더가 있습니다 — 선행 단계(IRSA 등) 완료 후 재렌더링하세요"
  fi
  k apply -f "$R/bluegreen/07-backend-tls.yaml"
  echo "HTTPRoute backend-tls 에 Lattice 도메인 할당 대기(최대 300s)..."
  wait_for "HTTPRoute/backend-tls 도메인 할당" 300 \
    resolve_httproute_domain "$GREEN_NAMESPACE" backend-tls
  bash "$PROJECT_ROOT/scripts/render.sh"
  guard_no_placeholder "$R/bluegreen/07-backend-tls.yaml"
  k apply -f "$R/bluegreen/07-backend-tls.yaml"
  kubectl -n "$GREEN_NAMESPACE" rollout status deploy/backend-tls --timeout=300s
  kubectl -n "$GREEN_NAMESPACE" rollout status deploy/backend-tls-client --timeout=300s
  # 신규 Lattice 서비스는 Host 등록이 데이터플레인에 전파되기 전 404 를 반환한다
  # (실측: 생성 ~1분 내 404 → 이후 200). run_6 의 502 와 같은 프로비저닝 창 — 폴링으로 판정.
  local code="" waited=0
  echo "end-to-end 경로 검증 — Lattice 프로비저닝 지연을 고려해 최대 120s 재시도..."
  while [ "$waited" -lt 120 ]; do
    code="$(http_code_in "$GREEN_NAMESPACE" deploy/backend-tls-client app '"$BACKEND_TLS_URL/"')"
    [ "$code" = 200 ] && break
    sleep 5; waited=$((waited + 5))
  done
  [ "$code" = 200 ] || die "backend-tls 검증 실패 (HTTP ${code:-없음}, ${waited}s 재시도)"
  ok "end-to-end 암호화 경로 200 (client → Lattice(https) → Pod(8443 TLS), ${waited}s 후 안정)"
}

# ── 계획 출력 ────────────────────────────────────────────────────────────────
plan() {
  echo "${C_B}blue/green 마이그레이션 계획${C_R} — 클러스터: $CLUSTER_NAME"
  echo "현재 진입점: $(edge_color)"
  echo
  local s st label
  for s in $(seq 1 10); do
    st="$(step_status "$s")"
    # 이미 클러스터에 적용된 선택 단계는 플래그와 무관하게 완료로 표시
    if [ "$st" = done ]; then
      label="${C_OK}[완료]${C_R}"
    elif { [ "$s" -eq 9 ] && [ "$WITH_AUTH" -ne 1 ]; } \
       || { [ "$s" -eq 10 ] && [ "$WITH_TLS" -ne 1 ]; }; then
      label="${C_DIM}[제외]${C_R}"
    else
      case "$st" in
        run) label="[수행]" ;;
        *)   label="${C_WARN}[대기]${C_R}" ;;
      esac
    fi
    printf ' %2d %b %-9s %s\n' "$s" "$label" "${STEP_NAMES[$((s-1))]}" "${STEP_DESCS[$((s-1))]}"
  done
  echo
  echo "계획만 출력했습니다. 실행하려면 --apply 를 붙여 다시 실행하세요."
  echo "  bash scripts/migrate.sh --apply [--with-auth] [--with-tls]"
}

if [ "$APPLY" -ne 1 ]; then
  plan
  exit 0
fi

# ── 실행 ────────────────────────────────────────────────────────────────────
for s in $(seq 1 10); do
  if [ "$ONLY" -gt 0 ]; then
    [ "$s" -eq "$ONLY" ] || continue
  else
    [ "$s" -ge "$FROM" ] || continue
    { [ "$s" -eq 9 ] && [ "$WITH_AUTH" -ne 1 ]; } && continue
    { [ "$s" -eq 10 ] && [ "$WITH_TLS" -ne 1 ]; } && continue
  fi
  st="$(step_status "$s")"
  if [ "$st" = done ] && [ "$ONLY" -eq 0 ]; then
    echo "${C_DIM}[SKIP]${C_R} 단계 $s ${STEP_NAMES[$((s-1))]} — 이미 완료"
    continue
  fi
  echo
  echo "${C_B}── 단계 $s/${#STEP_NAMES[@]} · ${STEP_NAMES[$((s-1))]} — ${STEP_DESCS[$((s-1))]}${C_R}"
  "run_$s"
done

echo
ok "마이그레이션 단계 실행 완료"
echo "  상태 확인 : bash scripts/migration-dashboard.sh"
echo "  즉시 롤백 : bash bluegreen/switch-edge.sh blue"
echo "  전체 원복 : bash scripts/rollback.sh"
