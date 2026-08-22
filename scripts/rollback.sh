#!/usr/bin/env bash
# 원복 — green 스택 전체 철거 + 진입점 blue 복귀. demo(blue)는 건드리지 않습니다.
#
#   bash scripts/rollback.sh                       # 계획만 출력 (기본, 변경 없음)
#   bash scripts/rollback.sh --apply               # 실제 철거 (확인 프롬프트)
#   bash scripts/rollback.sh --apply --yes         # 확인 생략
#   bash scripts/rollback.sh --apply --keep-irsa   # green IRSA(CloudFormation 스택) 유지
#   bash scripts/rollback.sh --apply --force       # blue 경로가 비정상이어도 진행
#
# 즉시 트래픽 롤백만 필요하면 이 스크립트 대신:  bash bluegreen/switch-edge.sh blue
#
# 철거 순서 (의존성 역순):
#   1 진입점을 blue 로 복귀 (edge 가 green 을 보고 있을 때만; blue 200 확인 후)
#   2 IAMAuthPolicy 삭제 (backend-auth, backend-tls-auth)
#   3 HTTPRoute 삭제 (backend, backend-tls) → 컨트롤러가 Lattice Service/TG 를 정리할 때까지 대기
#   4 bg-edge / ${GREEN_NAMESPACE} 네임스페이스 삭제
#   5 green frontend IRSA 삭제 (--keep-irsa 시 생략)
#   6 재렌더링 — green 관련 값이 플레이스홀더로 돌아가는 것은 정상입니다
#
# 주의:
#   - HTTPRoute 를 삭제하면 Lattice Service/Target Group 이 함께 삭제되고,
#     재생성 시 Lattice 도메인이 바뀝니다(MIGRATION-GUIDE 부록 A 실측).
#     재전환 시 migrate.sh 가 재렌더링으로 새 도메인을 자동 반영합니다.
#   - 관리형 정책(${LATTICE_INVOKE_POLICY_NAME}Managed)은 재사용을 위해 남깁니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

APPLY=0 YES=0 KEEP_IRSA=0 FORCE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --apply)     APPLY=1 ;;
    --yes)       YES=1 ;;
    --keep-irsa) KEEP_IRSA=1 ;;
    --force)     FORCE=1 ;;
    -h|--help)   sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "알 수 없는 옵션: $1 (--help 참조)" >&2; exit 1 ;;
  esac
  shift
done

if [ -t 1 ]; then
  C_OK=$'\033[1;32m' C_WARN=$'\033[1;33m' C_ERR=$'\033[1;31m' C_B=$'\033[1m' C_R=$'\033[0m'
else
  C_OK='' C_WARN='' C_ERR='' C_B='' C_R=''
fi
ok()   { echo "${C_OK}[ OK ]${C_R} $*"; }
warn() { echo "${C_WARN}[경고]${C_R} $*" >&2; }
die()  { echo "${C_ERR}[실패]${C_R} $*" >&2; exit 1; }

k()  { kubectl --request-timeout=15s "$@"; }
kq() { kubectl --request-timeout=15s "$@" 2>/dev/null; }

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

# 리소스가 사라질 때까지 유한 대기. 처음부터 없으면 성공.
# (kubectl 구버전은 부재 리소스에 wait --for=delete 가 NotFound 로 실패하므로 직접 처리.
#  wait 는 watch 스트림이라 --request-timeout 을 붙이지 않는다 — 자체 --timeout 이 상한)
wait_deleted() {
  local timeout="$1"; shift
  kq get "$@" >/dev/null || return 0
  kubectl wait --for=delete "$@" --timeout="$timeout" 2>/dev/null && return 0
  kq get "$@" >/dev/null || return 0   # wait 실패했지만 실제로는 사라진 레이스
  return 1
}

# 유한 대기 초과 처리 — 기본은 중단(die), --force 면 경고 후 진행
timeout_or_force() {
  local msg="$1"
  if [ "$FORCE" -eq 1 ]; then
    warn "$msg — --force 로 계속 진행합니다"
  else
    die "$msg
       Gateway API Controller 가 finalizer 를 정리하지 못하는 상태일 수 있습니다.
       컨트롤러(ns: $LATTICE_SYSTEM_NAMESPACE)를 복구한 뒤 재시도하거나 --force 로 강행하세요."
  fi
}

iamauthpolicy_crd_exists() {
  kq get crd iamauthpolicies.application-networking.k8s.aws >/dev/null
}

# ── 현재 상태 수집 (읽기 전용) ───────────────────────────────────────────────
kq get ns "$APP_NAMESPACE" >/dev/null \
  || die "클러스터 접근 불가 또는 '$APP_NAMESPACE' 네임스페이스 없음 — kubeconfig 를 확인하세요"

COLOR="$(edge_color)"
GREEN_NS_EXISTS=0; kq get ns "$GREEN_NAMESPACE" >/dev/null && GREEN_NS_EXISTS=1
EDGE_NS_EXISTS=0;  kq get ns bg-edge >/dev/null && EDGE_NS_EXISTS=1
IRSA_ARN="$(resolve_sa_role_arn "$GREEN_NAMESPACE" frontend || echo '없음')"
GREEN_RES=""
[ "$GREEN_NS_EXISTS" -eq 1 ] && GREEN_RES="$(kq -n "$GREEN_NAMESPACE" get deploy,svc,httproute -o name | sed 's/^/    /' || true)"

echo "${C_B}원복 계획${C_R} — 클러스터: $CLUSTER_NAME"
echo "  현재 진입점            : $COLOR"
echo "  ${GREEN_NAMESPACE} 존재 : $([ "$GREEN_NS_EXISTS" -eq 1 ] && echo 예 || echo 아니오)"
echo "  bg-edge 존재           : $([ "$EDGE_NS_EXISTS" -eq 1 ] && echo 예 || echo 아니오)"
echo "  green frontend IRSA    : $IRSA_ARN"
if [ -n "$GREEN_RES" ]; then
  echo "  삭제 대상(${GREEN_NAMESPACE}):"
  echo "$GREEN_RES"
fi
echo
echo "  절차: ① 진입점 blue 복귀 → ② IAMAuthPolicy 삭제 → ③ HTTPRoute 삭제(대기)"
echo "        → ④ bg-edge/${GREEN_NAMESPACE} 네임스페이스 삭제 → ⑤ IRSA 삭제$([ "$KEEP_IRSA" -eq 1 ] && echo '(생략)') → ⑥ 재렌더링"
echo "  주의: HTTPRoute 삭제 시 Lattice Service 도 삭제되며, 재생성 시 도메인이 바뀝니다."
echo "        demo(blue)와 관리형 정책(${LATTICE_INVOKE_POLICY_NAME}Managed)은 건드리지 않습니다."

if [ "$APPLY" -ne 1 ]; then
  echo
  echo "계획만 출력했습니다. 실제 철거하려면 --apply 를 붙여 다시 실행하세요."
  exit 0
fi

if [ "$YES" -ne 1 ]; then
  echo
  printf "green 스택을 전부 철거합니다. 계속하려면 'yes' 를 입력하세요: "
  read -r _ans
  [ "$_ans" = yes ] || die "사용자 중단"
fi

# ── ① 진입점 blue 복귀 ──────────────────────────────────────────────────────
case "$COLOR" in
  green)
    BLUE_CODE=""
    if kq -n "$APP_NAMESPACE" get deploy frontend >/dev/null; then
      BLUE_CODE="$(kq -n "$APP_NAMESPACE" exec deploy/frontend -c app -- \
        curl -s -m 8 -o /dev/null -w '%{http_code}' "http://backend.${CLOUDMAP_NAMESPACE}/" || true)"
    fi
    if [ "$BLUE_CODE" != 200 ] && [ "$FORCE" -ne 1 ]; then
      die "blue 경로 확인 실패(HTTP ${BLUE_CODE:-없음}) — 지금 blue 로 돌리면 트래픽이 끊깁니다.
       demo 를 복구한 뒤 재시도하거나, 그래도 철거하려면 --force 를 붙이세요."
    fi
    bash "$PROJECT_ROOT/bluegreen/switch-edge.sh" blue
    # demo 내부 검증은 Envoy 경유 경로라 edge 데이터패스(Cloud Map 직접 해석)와 다르다.
    # 비가역 지점(③ Route 삭제) 전에 실제 진입점 경로를 실측한다.
    EDGE_CODE="$(kq -n bg-edge exec deploy/edge -c nginx -- \
      sh -c "curl -s -m 8 -o /dev/null -w '%{http_code}' http://localhost/" || true)"
    if [ "$EDGE_CODE" != 200 ] && [ "$FORCE" -ne 1 ]; then
      die "blue 복귀 후 edge 경유 검증 실패(HTTP ${EDGE_CODE:-없음}) — 진입점 트래픽이 blue 로 살아있지 않아 철거를 중단합니다 (--force 로 강행)"
    fi
    ok "진입점 blue 복귀 (edge 경유 실측 HTTP ${EDGE_CODE:-없음})"
    ;;
  blue)
    ok "진입점은 이미 blue 입니다"
    ;;
  none)
    # 'pod 없음'과 '조회 실패'를 구분 — deploy 는 있는데 pod 를 못 찾으면
    # 일시 API 오류로 green 서빙 중일 수 있으므로 fail-closed.
    if kq -n bg-edge get deploy edge >/dev/null; then
      [ "$FORCE" -eq 1 ] || die "edge deploy 는 있으나 pod 상태를 확인할 수 없습니다 — green 서빙 중일 수 있습니다. 잠시 후 재시도하거나 --force 로 강행하세요."
      warn "edge pod 미확인 상태에서 --force 로 진행합니다"
    else
      echo "edge 미배포 — 진입점 전환 생략"
    fi
    ;;
  *)
    # unknown = pod 는 있으나 설정 확인 실패(API 순단 등). green 서빙 중일 수 있으므로 fail-closed.
    [ "$FORCE" -eq 1 ] || die "edge 상태 확인 실패(unknown) — green 트래픽을 서빙 중일 수 있습니다. 잠시 후 재시도하거나 --force 로 강행하세요."
    warn "edge 상태 unknown 인 채 --force 로 진행합니다"
    ;;
esac

# kubectl delete 기본값(--wait=true)은 finalizer 가 풀릴 때까지 무기한 블록한다.
# 컨트롤러 장애(=원복이 가장 필요한 상황)에서 행업하지 않도록
# 모든 삭제는 --wait=false 로 요청만 하고, 대기는 유한 타임아웃의 kubectl wait 가 담당한다.

# ── ② IAMAuthPolicy 삭제 ────────────────────────────────────────────────────
if [ "$GREEN_NS_EXISTS" -eq 1 ] && iamauthpolicy_crd_exists; then
  k -n "$GREEN_NAMESPACE" delete iamauthpolicy backend-auth backend-tls-auth \
    --wait=false --ignore-not-found
  wait_deleted 120s -n "$GREEN_NAMESPACE" iamauthpolicy/backend-auth \
    && wait_deleted 120s -n "$GREEN_NAMESPACE" iamauthpolicy/backend-tls-auth \
    || timeout_or_force "IAMAuthPolicy 삭제 대기 초과(120s)"
  ok "IAMAuthPolicy 정리"
fi

# ── ③ HTTPRoute 삭제 → Lattice 정리 대기 ────────────────────────────────────
if [ "$GREEN_NS_EXISTS" -eq 1 ]; then
  k -n "$GREEN_NAMESPACE" delete httproute backend backend-tls \
    --wait=false --ignore-not-found
  # 컨트롤러가 Lattice Service/TG 를 지우는 동안 finalizer 가 붙어 있습니다.
  wait_deleted 300s -n "$GREEN_NAMESPACE" httproute/backend \
    && wait_deleted 300s -n "$GREEN_NAMESPACE" httproute/backend-tls \
    || timeout_or_force "HTTPRoute 삭제 대기 초과(300s) — Lattice Service 가 남아 있을 수 있습니다"
  ok "HTTPRoute 정리 (Lattice Service/Target Group 도 컨트롤러가 함께 정리)"
fi

# ── ④ 네임스페이스 삭제 ─────────────────────────────────────────────────────
[ "$EDGE_NS_EXISTS" -eq 1 ] && k delete ns bg-edge --wait=false --ignore-not-found
if [ "$GREEN_NS_EXISTS" -eq 1 ]; then
  k delete ns "$GREEN_NAMESPACE" --wait=false --ignore-not-found
  wait_deleted 300s "ns/$GREEN_NAMESPACE" \
    || warn "네임스페이스 삭제 대기 초과 — 'kubectl get ns $GREEN_NAMESPACE' 로 확인하세요"
fi
ok "네임스페이스 정리 (요청 완료 — bg-edge 는 백그라운드에서 정리됩니다)"

# ── ⑤ green IRSA 삭제 ───────────────────────────────────────────────────────
if [ "$KEEP_IRSA" -ne 1 ]; then
  if eksctl delete iamserviceaccount \
      --cluster "$CLUSTER_NAME" --region "$AWS_REGION" \
      --namespace "$GREEN_NAMESPACE" --name frontend; then
    ok "green frontend IRSA 삭제 (관리형 정책은 유지)"
  else
    warn "IRSA 스택 삭제 실패 — 'eksctl get iamserviceaccount --cluster $CLUSTER_NAME' 로 확인하세요"
  fi
else
  echo "IRSA 유지(--keep-irsa)"
fi

# ── ⑥ 재렌더링 ──────────────────────────────────────────────────────────────
bash "$PROJECT_ROOT/scripts/render.sh" || true
echo "  (green 값이 *_NOT_RESOLVED_YET 플레이스홀더로 돌아간 것은 정상입니다 — 재전환 시 자동 반영)"

echo
ok "원복 완료 — demo(blue)는 변경하지 않았습니다"
echo "  재전환: bash scripts/migrate.sh --apply"
