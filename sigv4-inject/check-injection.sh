#!/usr/bin/env bash
# sigv4-proxy 사이드카 주입 누락 탐지
#
#   bash sigv4-inject/check-injection.sh              # 전체 네임스페이스
#   bash sigv4-inject/check-injection.sh demo-green   # 특정 네임스페이스
#
# 왜 필요한가:
#   웹훅을 failurePolicy: Ignore 로 두면 컨트롤러 장애가 Pod 생성을 막지 않습니다(의도).
#   그 대가로 **컨트롤러가 죽은 동안 만들어진 Pod 는 사이드카 없이 조용히 Ready 가 됩니다.**
#   실측: 컨트롤러 0 replica 상태에서 주입 어노테이션이 붙은 Pod 가 정상 생성되고
#         containers=[app] 뿐이며 앱 호출은 000 이었습니다. 이벤트도 경고도 남지 않습니다.
#
#   컨트롤러는 주입 성공 시 Pod 에 다음 어노테이션을 추가합니다.
#     sidecar.aws.signing-proxy/status: injected
#   따라서 "주입을 요청했는데 status 가 injected 가 아닌 Pod" 가 곧 누락 Pod 입니다.
#
# 운영 권장:
#   - 이 질의를 주기적으로 실행하고 결과가 비어 있지 않으면 알람
#   - 컨트롤러 Deployment 의 availableReplicas 를 별도로 모니터링
#   - 배포 파이프라인에서 롤아웃 직후 게이트로 사용 (누락 시 exit 1)
set -euo pipefail

NS_ARG="${1:-}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$NS_ARG" ]; then
  echo "대상 네임스페이스: $NS_ARG"
  kubectl get pods -n "$NS_ARG" -o json > "$WORK/pods.json"
else
  echo "대상: 전체 네임스페이스"
  kubectl get pods --all-namespaces -o json > "$WORK/pods.json"
fi

# 주의: python3 - <<'PY' 는 stdin 을 프로그램으로 소비하므로 JSON 을 파이프로 넘길 수 없습니다.
#       파일 경로를 환경변수로 전달합니다.
PODS_FILE="$WORK/pods.json" INJECT_NS="${SIGV4_INJECT_NAMESPACE:-sigv4-inject}" python3 - <<'PY'
import json
import os
import sys

TRUTHY = {"y", "yes", "true", "on"}
SIDECAR = "sidecar-aws-sigv4-proxy"

with open(os.environ["PODS_FILE"]) as fh:
    data = json.load(fh)

missing = []
ok = 0

for pod in data.get("items", []):
    meta = pod["metadata"]
    ann = meta.get("annotations") or {}
    if ann.get("sidecar.aws.signing-proxy/inject", "").lower() not in TRUTHY:
        continue
    names = [c["name"] for c in pod["spec"]["containers"]]
    injected = ann.get("sidecar.aws.signing-proxy/status") == "injected"
    if injected and SIDECAR in names:
        ok += 1
    else:
        missing.append((
            meta["namespace"],
            meta["name"],
            ann.get("sidecar.aws.signing-proxy/status", "<none>"),
            names,
        ))

print("  주입 정상: %d개" % ok)
if not missing:
    print("  주입 누락: 없음")
    sys.exit(0)

print("  주입 누락: %d개  ← 컨트롤러 장애 중 생성된 Pod 로 의심됩니다" % len(missing))
for ns, name, status, names in missing:
    print("    - %s/%s  status=%s  containers=%s" % (ns, name, status, names))
print()
print("  조치:")
print("    kubectl -n %s get deploy      # 컨트롤러 가용성 확인" % os.environ.get("INJECT_NS", "sigv4-inject"))
print("    kubectl -n <ns> rollout restart deploy/<name>   # 재주입")
sys.exit(1)
PY
