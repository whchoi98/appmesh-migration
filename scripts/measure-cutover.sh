#!/usr/bin/env bash
# 전환 무중단 측정 — edge 경유 연속 요청의 HTTP 코드를 집계 (MIGRATION-GUIDE 부록 C 방식)
#
#   bash scripts/measure-cutover.sh                    # 300회, 0.2s 간격 (기본)
#   bash scripts/measure-cutover.sh 500 0.1            # 500회, 0.1s 간격
#   bash scripts/measure-cutover.sh 300 0.2 --url http://edge.bg-edge/
#   bash scripts/measure-cutover.sh --from demo-green/frontend   # 발신 Pod 변경
#
# 측정 중 다른 터미널에서 전환/롤백을 실행하세요:
#   bash bluegreen/switch-edge.sh green   (또는 blue)
#
# 요청은 발신 Pod(기본 demo/frontend 의 app 컨테이너)에서 edge Service 로 보내는
# 클러스터 내부 경로이며, 읽기 전용 — 클러스터 상태를 변경하지 않습니다.
# 실패(비 200)가 1건이라도 있으면 exit 1 (파이프라인 게이트로 사용 가능).
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

COUNT=300 INTERVAL=0.2 URL="http://edge.bg-edge/" SRC="demo/frontend"
POSITIONAL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --url)  URL="${2:?--url 뒤에 대상 URL이 필요합니다}"; shift ;;
    --from) SRC="${2:?--from 뒤에 <namespace>/<deployment> 형식이 필요합니다}"; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)
      POSITIONAL=$((POSITIONAL + 1))
      case "$POSITIONAL" in
        1) COUNT="$1" ;;
        2) INTERVAL="$1" ;;
        *) echo "알 수 없는 인자: $1 (--help 참조)" >&2; exit 1 ;;
      esac ;;
  esac
  shift
done

# 인자 검증 — 오타가 조용한 오동작이 되지 않도록 즉시 차단
case "$COUNT" in ''|*[!0-9]*|0) echo "ERROR: 요청 수는 1 이상의 정수여야 합니다: '$COUNT'" >&2; exit 1 ;; esac
[[ "$INTERVAL" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "ERROR: 간격은 초 단위 숫자여야 합니다 (예: 0.2): '$INTERVAL'" >&2; exit 1; }
[[ "$SRC" == */* ]] || { echo "ERROR: --from 은 <namespace>/<deployment> 형식입니다: '$SRC'" >&2; exit 1; }
SRC_NS="${SRC%%/*}"; SRC_DEPLOY="${SRC#*/}"

kq() { kubectl --request-timeout=10s "$@" 2>/dev/null; }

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

# ── 사전 점검 ────────────────────────────────────────────────────────────────
kq -n bg-edge get deploy edge >/dev/null \
  || { echo "ERROR: edge 미배포 — 먼저 'bash scripts/migrate.sh --apply' 로 7단계(edge)까지 완료하세요" >&2; exit 1; }
kq -n "$SRC_NS" get deploy "$SRC_DEPLOY" >/dev/null \
  || { echo "ERROR: 발신 Pod 없음: $SRC_NS/$SRC_DEPLOY — '--from demo-green/frontend' 등으로 지정하세요" >&2; exit 1; }
if kq -n "$GREEN_NAMESPACE" get iamauthpolicy backend-auth >/dev/null; then
  echo "주의: IAMAuthPolicy(backend-auth) 적용 상태 — green 구간은 403 으로 집계됩니다." >&2
  echo "      순수 무중단 측정이 목적이면 정책을 잠시 제거 후 측정하세요 (측정 후 05 재적용)." >&2
fi

DURATION="$(awk -v c="$COUNT" -v i="$INTERVAL" 'BEGIN{printf "%.0f", c*i}')"
echo "=== 전환 무중단 측정 ==="
echo "  대상 URL : $URL"
echo "  발신 Pod : $SRC_NS/deploy/$SRC_DEPLOY (app 컨테이너)"
echo "  요청     : ${COUNT}회 × ${INTERVAL}s 간격 (예상 소요 약 ${DURATION}s)"
echo "  시작 edge upstream: $(edge_color)   시각: $(date -u +%H:%M:%S)"
echo "  → 측정 중 다른 터미널에서: bash bluegreen/switch-edge.sh green|blue"
echo

# ── 측정 ────────────────────────────────────────────────────────────────────
# 루프는 Pod 내부에서 실행(요청 간격이 kubectl 왕복에 오염되지 않음), 집계는 로컬 awk.
# 각 줄 = "<요청 인덱스> <HTTP 코드>" — 실패가 '언제' 났는지 전환 시점과 대조 가능.
RC=0
kubectl -n "$SRC_NS" exec "deploy/$SRC_DEPLOY" -c app -- sh -c \
  "for i in \$(seq 1 $COUNT); do printf '%s ' \$i; curl -s -o /dev/null -w '%{http_code}\n' -m 2 $URL; sleep $INTERVAL; done" \
| awk -v total="$COUNT" '
  {
    codes[$2]++; n++
    if ($2 != "200") { fails++; if (fails <= 20) failidx[fails] = "#" $1 " -> " $2 }
    if (n % 50 == 0) printf("  ... %d/%d\n", n, total) > "/dev/stderr"
  }
  END {
    print ""
    print "코드별 분포:"
    for (c in codes) printf("  %4s : %d\n", c, codes[c])
    printf("총 %d 요청 / 실패 %d건 (%.1f%%)\n", n, fails, (n ? 100.0 * fails / n : 0))
    if (fails > 0) {
      print "실패 요청 (최대 20개):"
      for (i = 1; i <= fails && i <= 20; i++) print "  " failidx[i]
    } else {
      print "무중단 확인 — 실패 0건"
    }
    exit (fails > 0 ? 1 : 0)
  }' || RC=1

echo
echo "  종료 edge upstream: $(edge_color)   시각: $(date -u +%H:%M:%S)"
exit "$RC"
