#!/usr/bin/env bash
# 진입점을 blue ↔ green 으로 전환 (nginx graceful reload)
#
#   bash bluegreen/switch-edge.sh green
#   bash bluegreen/switch-edge.sh blue     # 롤백
#
# 실제 환경에서는 ALB 타깃그룹 변경 또는 Route 53 레코드 변경에 해당합니다.
# 어느 방식이든 blue 와 green 이 동시에 정상인 상태에서 스위치만 옮기므로
# 요청 실패가 발생하지 않습니다.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

COLOR="${1:-}"
case "$COLOR" in
  blue|green) ;;
  *) echo "사용법: $0 {blue|green}" >&2; exit 1 ;;
esac

# Running 이면서 종료 예정이 아닌 pod 전부를 전환한다.
# items[0] 단일 선택은 rolling update 창에서 죽어가는 pod 만 바꾸는 사고가 있었다.
PODS="$(kubectl -n bg-edge get pod -l app=edge \
  --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.metadata.name} {.metadata.deletionTimestamp}{"\n"}{end}' \
  | awk 'NF==1 {print $1}')"
[ -n "$PODS" ] || { echo "ERROR: 실행 중인 edge pod 가 없습니다" >&2; exit 1; }

for POD in $PODS; do
  echo "$(date -u +%H:%M:%S.%3N) 전환 시작 → $COLOR (pod=$POD)"
  kubectl -n bg-edge exec "$POD" -c nginx -- sh -c \
    "cp /seed/${COLOR}.conf /etc/nginx/conf.d/default.conf && nginx -t -q && nginx -s reload"
  echo "$(date -u +%H:%M:%S.%3N) 전환 완료 → $COLOR (pod=$POD)"
done

echo "현재 upstream:"
kubectl -n bg-edge exec "${PODS%%$'\n'*}" -c nginx -- grep -E 'proxy_pass|proxy_set_header' /etc/nginx/conf.d/default.conf
