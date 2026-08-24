#!/usr/bin/env bash
# 마이그레이션 상태 대시보드 — 클러스터를 읽어 blue/green 전환 국면을 시각화 (읽기 전용)
#
#   bash scripts/migration-dashboard.sh              # 1회 출력
#   bash scripts/migration-dashboard.sh --watch      # 5초 간격 갱신
#   bash scripts/migration-dashboard.sh --watch 10   # 10초 간격
#   bash scripts/migration-dashboard.sh --no-color
#
# kubectl 읽기 호출만 수행하며 어떤 리소스도 변경하지 않습니다.
# 리소스 부재는 오류가 아니라 '해당 단계 미도달'로 표시합니다 (그래서 set -e 없음).
set -uo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

WATCH=0 INTERVAL=5 USE_COLOR=auto
while [ $# -gt 0 ]; do
  case "$1" in
    --watch)
      WATCH=1
      # 간격 0 은 busy-loop(초당 수백 회 kubectl 호출)이 되므로 1 이상만 허용
      if [ $# -gt 1 ] && [[ "${2:-}" =~ ^[1-9][0-9]*$ ]]; then INTERVAL="$2"; shift; fi ;;
    --no-color) USE_COLOR=0 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션: $1 (--help 참조)" >&2; exit 1 ;;
  esac
  shift
done

if [ "$USE_COLOR" = auto ]; then { [ -t 1 ] && USE_COLOR=1; } || USE_COLOR=0; fi
if [ "$USE_COLOR" = 1 ]; then
  BLU=$'\033[1;34m' GRN=$'\033[1;32m' YEL=$'\033[1;33m' RED=$'\033[1;31m'
  DIM=$'\033[2m' BLD=$'\033[1m' RST=$'\033[0m'
else
  BLU='' GRN='' YEL='' RED='' DIM='' BLD='' RST=''
fi

kq() { kubectl --request-timeout=5s "$@" 2>/dev/null; }

# 체크리스트 마커
mk() { if [ "$1" = 1 ]; then echo "${GRN}✔${RST}"; else echo "${DIM}·${RST}"; fi }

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

# 네임스페이스의 Pod 를 '이름 ready/total phase [sidecar]' 줄로 출력
pods_lines() {
  local ns="$1" line name phase cstat total ready tags
  kq -n "$ns" get pods -o jsonpath='{range .items[*]}{.metadata.name}|{.status.phase}|{range .status.containerStatuses[*]}{.name}={.ready},{end}{"\n"}{end}' \
  | while IFS='|' read -r name phase cstat; do
      [ -n "$name" ] || continue
      total=0; ready=0; tags=""
      local c cname cready
      IFS=',' read -ra _cs <<< "$cstat"
      for c in "${_cs[@]}"; do
        [ -n "$c" ] || continue
        cname="${c%%=*}"; cready="${c#*=}"
        total=$((total + 1))
        [ "$cready" = true ] && ready=$((ready + 1))
        case "$cname" in
          envoy)                                tags="$tags envoy" ;;
          sigv4-proxy|sidecar-aws-sigv4-proxy)  tags="$tags sigv4" ;;
        esac
      done
      printf '     %-28s %d/%d  %-9s%s\n' "$name" "$ready" "$total" "$phase" \
        "${tags:+ ${DIM}[사이드카:${tags} ]${RST}}"
    done
}

render_dashboard() {
  # ── 상태 수집 (전부 읽기 전용) ──────────────────────────────────────────
  local now ctx reachable=1
  now="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  ctx="$(kq config current-context || echo '?')"
  kq get --raw=/readyz >/dev/null || reachable=0

  local color="" edge_ready=""
  local gw_prog="" gw_listeners="" ctrl_ready=0
  local mesh_ok=0 vn=0 vs=0 blue_pods="" green_pods=""
  local routes="" iap="" irsa_ok=0
  local ck_ctrl=0 ck_gw=0 ck_irsa=0 ck_stack=0 ck_fe=0
  local ck_edge=0 ck_switch=0 ck_auth=0 ck_tls=0 ck_cleanup=0 fe_stale=0
  if [ "$reachable" -eq 1 ]; then
    color="$(edge_color)"
    edge_ready="$(kq -n bg-edge get deploy edge -o jsonpath='{.status.readyReplicas}/{.spec.replicas}')" || true
    gw_prog="$(kq -n "$LATTICE_SYSTEM_NAMESPACE" get gateway "$SERVICE_NETWORK_NAME" \
      -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}')" || true
    gw_listeners="$(kq -n "$LATTICE_SYSTEM_NAMESPACE" get gateway "$SERVICE_NETWORK_NAME" \
      -o jsonpath='{range .spec.listeners[*]}{.name}:{.port}/{.protocol}  {end}')" || true
    kq -n "$LATTICE_SYSTEM_NAMESPACE" get deploy -o name | grep -q . && ctrl_ready=1
    kq get mesh "$MESH_NAME" >/dev/null && mesh_ok=1
    vn="$(kq -n "$APP_NAMESPACE" get virtualnodes.appmesh.k8s.aws -o name | grep -c . || true)"
    vs="$(kq -n "$APP_NAMESPACE" get virtualservices.appmesh.k8s.aws -o name | grep -c . || true)"
    blue_pods="$(pods_lines "$APP_NAMESPACE")"
    green_pods="$(pods_lines "$GREEN_NAMESPACE")"
    routes="$(kq -n "$GREEN_NAMESPACE" get httproute -o jsonpath='{range .items[*]}{.metadata.name}|{.metadata.annotations.application-networking\.k8s\.aws/lattice-assigned-domain-name}{"\n"}{end}')" || true
    iap="$(kq -n "$GREEN_NAMESPACE" get iamauthpolicies.application-networking.k8s.aws \
      -o jsonpath='{range .items[*]}{.metadata.name}  {end}')" || true
    resolve_sa_role_arn "$GREEN_NAMESPACE" frontend >/dev/null && irsa_ok=1

    # Route 재생성으로 도메인이 바뀌면 frontend 의 sigv4 --host 가 구 도메인으로 남는다.
    # 스테일이면 재렌더링+재배포가 필요하므로 대시보드에서 즉시 드러낸다.
    local _dom _feargs
    _dom="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend)" || _dom=""
    if [ -n "$_dom" ] && kq -n "$GREEN_NAMESPACE" get deploy frontend >/dev/null; then
      _feargs="$(kq -n "$GREEN_NAMESPACE" get deploy frontend \
        -o jsonpath='{.spec.template.spec.containers[*].args}')" || _feargs=""
      if [ -n "$_feargs" ] && ! echo "$_feargs" | grep -qF "$_dom"; then
        fe_stale=1
      fi
    fi

    # ── 체크리스트 판정 (클러스터 불통 시에는 낭비 호출 없이 건너뜀) ──────
    ck_ctrl="$ctrl_ready"; ck_irsa="$irsa_ok"
    [ "$gw_prog" = True ] && ck_gw=1
    { kq -n "$GREEN_NAMESPACE" get deploy backend >/dev/null \
      && resolve_httproute_domain "$GREEN_NAMESPACE" backend >/dev/null; } && ck_stack=1
    kq -n "$GREEN_NAMESPACE" get deploy frontend >/dev/null && ck_fe=1
    kq -n bg-edge get deploy edge >/dev/null && ck_edge=1
    [ "$color" = green ] && ck_switch=1
    kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-auth >/dev/null && ck_auth=1
    { kq -n "$GREEN_NAMESPACE" get deploy backend-tls >/dev/null \
      && kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-tls-auth >/dev/null; } && ck_tls=1
    # blue 정리 = demo 에 App Mesh 흔적(Mesh/VirtualNode)이 더 이상 없음
    { [ "$mesh_ok" -eq 0 ] && [ "${vn:-0}" -eq 0 ]; } && ck_cleanup=1
  fi

  # ── 출력 ───────────────────────────────────────────────────────────────
  echo "${BLD}════ App Mesh → VPC Lattice 마이그레이션 대시보드 ═══════════════════════${RST}"
  echo " 클러스터: ${CLUSTER_NAME} (${AWS_REGION})   컨텍스트: ${ctx}"
  echo " 시각: ${now}$([ "$WATCH" -eq 1 ] && echo "   (${INTERVAL}s 간격 갱신 — Ctrl-C 종료)")"
  echo

  if [ "$reachable" -ne 1 ]; then
    echo " ${RED}클러스터에 접근할 수 없습니다.${RST} kubeconfig / VPN / 엔드포인트 접근성을 확인하세요."
    return 0
  fi

  # 트래픽 경로 다이어그램 — 활성 경로를 색으로 강조
  local aB dB aG dG tagB="" tagG=""
  case "$color" in
    blue)  aB="${BLU}${BLD}" dB="═▶" aG="${DIM}" dG="┄▶" tagB=" ◀ ACTIVE" ;;
    green) aG="${GRN}${BLD}" dG="═▶" aB="${DIM}" dB="┄▶" tagG=" ◀ ACTIVE" ;;
    *)     aB="${DIM}" dB="┄▶" aG="${DIM}" dG="┄▶" ;;
  esac
  # 인증 상태를 GREEN 경로 라벨에 동적으로 반영 (edge 하네스는 무서명이므로 auth ON 이면 403)
  local green_note
  if [ "$ck_auth" -eq 1 ]; then
    green_note="https · IAM auth ${YEL}ON${RST}${aG} — 무서명 edge 는 403 (문서화된 제약)"
  else
    green_note="https · IAM auth OFF — 무서명 통과"
  fi
  echo "${BLD}── 트래픽 경로 (edge 데이터패스) ────────────────────────────────────────${RST}"
  if [ "$color" = none ]; then
    echo "   client ─▶ ${DIM}[ edge 미배포 ]${RST} — 진입점 전환 전 단계입니다"
  else
    echo "   client ─▶ [ edge ${edge_ready:-?} ]"
  fi
  echo "              ├─${dB} ${aB}BLUE  · edge ─▶ backend.${CLOUDMAP_NAMESPACE} (http, App Mesh/Cloud Map)${RST}${BLU}${tagB}${RST}"
  echo "              └─${dG} ${aG}GREEN · edge ─▶ Lattice backend 도메인 (${green_note}${aG})${RST}${GRN}${tagG}${RST}"
  echo "   ${DIM}앱 내부 호출 경로: demo frontend ─▶ envoy ─▶ backend · demo-green frontend ─▶ sigv4 ─▶ Lattice ─▶ backend${RST}"
  echo

  echo "${BLD}── BLUE (${APP_NAMESPACE} · App Mesh) ───────────────────────────────────${RST}"
  echo "   App Mesh: Mesh $([ "$mesh_ok" -eq 1 ] && echo "${MESH_NAME}" || echo "${DIM}없음${RST}")   VirtualNode ${vn:-0}   VirtualService ${vs:-0}"
  if [ -n "$blue_pods" ]; then echo "$blue_pods"; else echo "     ${DIM}(pod 없음)${RST}"; fi
  echo

  echo "${BLD}── GREEN (${GREEN_NAMESPACE} · VPC Lattice) ─────────────────────────────${RST}"
  echo "   IRSA: $([ "$irsa_ok" -eq 1 ] && echo "${GRN}있음${RST}" || echo "${DIM}없음${RST}")   IAMAuthPolicy: ${iap:-${DIM}없음${RST}}"
  if [ -n "$routes" ]; then
    local rname rdom
    while IFS='|' read -r rname rdom; do
      [ -n "$rname" ] || continue
      echo "   HTTPRoute ${rname} → ${rdom:-${YEL}도메인 할당 대기${RST}}"
    done <<< "$routes"
  else
    echo "   HTTPRoute: ${DIM}없음${RST}"
  fi
  if [ -n "$green_pods" ]; then echo "$green_pods"; else echo "     ${DIM}(pod 없음)${RST}"; fi
  if [ "$fe_stale" -eq 1 ]; then
    echo "   ${RED}⚠ frontend sigv4 --host 가 현재 Route 도메인과 불일치 (Route 재생성으로 도메인 변경)${RST}"
    echo "   ${RED}  → bash scripts/migrate.sh --apply 로 재렌더링+재배포 필요${RST}"
  fi
  echo

  echo "${BLD}── GATEWAY (${LATTICE_SYSTEM_NAMESPACE}) ────────────────────────────────${RST}"
  echo "   ${SERVICE_NETWORK_NAME}: PROGRAMMED=$([ "$gw_prog" = True ] && echo "${GRN}True${RST}" || echo "${YEL}${gw_prog:-없음}${RST}")"
  echo "   리스너: ${gw_listeners:-${DIM}없음${RST}}"
  echo

  echo "${BLD}── 마이그레이션 체크리스트 (클러스터 상태에서 추론) ─────────────────────${RST}"
  echo "   $(mk "$ck_ctrl") Gateway API Controller 설치"
  echo "   $(mk "$ck_gw") Gateway PROGRAMMED"
  echo "   $(mk "$ck_irsa") green frontend IRSA"
  echo "   $(mk "$ck_stack") green 스택 (backend + Route 도메인)"
  echo "   $(mk "$ck_fe") green frontend (sigv4-proxy)"
  echo "   $(mk "$ck_edge") 진입점 하네스 (bg-edge)"
  echo "   $(mk "$ck_switch") 트래픽 전환 → green"
  echo "   $(mk "$ck_auth") IAMAuthPolicy (mTLS 대체 인가)"
  echo "   $(mk "$ck_tls") end-to-end 암호화 (backend-tls)"
  echo "   $(mk "$ck_cleanup") blue 정리 (Phase 6 — App Mesh 리소스 제거)"
  echo
  echo "${DIM} 전환: bash bluegreen/switch-edge.sh {blue|green}   오케스트레이션: scripts/migrate.sh   원복: scripts/rollback.sh${RST}"
}

if [ "$WATCH" -eq 1 ]; then
  trap 'printf "\n"; exit 0' INT
  while true; do
    buf="$(render_dashboard)"
    printf '\033[H\033[2J%s\n' "$buf"
    sleep "$INTERVAL"
  done
else
  render_dashboard
fi
