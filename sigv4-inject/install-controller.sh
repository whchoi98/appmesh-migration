#!/usr/bin/env bash
# aws-sigv4-proxy-admission-controller 설치 — sigv4-proxy 사이드카 자동 주입
#
# 어노테이션이 붙은 Pod 에 sigv4-proxy 를 사이드카로 주입합니다.
# App Mesh 의 사이드카 인젝터와 같은 역할입니다.
#
# ⚠ 차트 기본값을 그대로 쓰지 않습니다. 이유:
#   차트가 만드는 MutatingWebhookConfiguration 은
#     - failurePolicy 를 지정하지 않습니다 → 쿠버네티스 기본값 Fail
#     - namespaceSelector / objectSelector 가 없습니다 → 클러스터 전체 Pod CREATE 를 가로챔
#   두 조건이 겹치면 컨트롤러가 죽는 순간 **클러스터 전체에서 Pod 생성이 실패**합니다.
#   컨트롤러 자신의 Pod 도 생성되지 못해 복구 불가 상태(deadlock)가 될 수 있습니다.
#
#   그래서 이 스크립트는
#     1) 웹훅 설정을 제외한 리소스를 먼저 적용하고 컨트롤러가 Ready 될 때까지 기다린 뒤
#     2) failurePolicy=Ignore + namespaceSelector 를 넣은 웹훅 설정을 적용합니다
#
#   주입 대상 네임스페이스에는 라벨이 필요합니다:
#     kubectl label ns <ns> sigv4-proxy-injection=enabled
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)/env.sh"

CHART=eks/aws-sigv4-proxy-admission-controller
NS="$SIGV4_INJECT_NAMESPACE"
# 차트 기본 이름은 릴리스명+차트명이라 Service 이름이 63자를 넘어 생성이 실패합니다.
#   The Service "...-webhook-service" is invalid: metadata.name: must be no more than 63 characters
# fullnameOverride 로 짧게 고정합니다.
NAME=sigv4-proxy-injector
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

helm repo add eks https://aws.github.io/eks-charts 2>/dev/null || true
helm repo update eks >/dev/null

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# 차트 기본 사이드카 이미지는 1.0 입니다. .env 의 버전으로 덮어씁니다.
# 컨트롤러 이미지도 덮어씁니다 — 차트 기본값 1.0 은 upstream-url-scheme /
# unsigned-payload 어노테이션을 무시합니다(그 코드가 없는 빌드). Lattice HTTP:80
# 리스너에서는 프록시가 HTTPS 로 보내 502 가 됩니다. 실측 확인한 항목입니다.
helm template "$NAME" "$CHART" --version "$SIGV4_INJECT_CHART_VERSION" \
  --namespace "$NS" \
  --set "fullnameOverride=${NAME}" \
  --set "env.awsSigV4ProxyImage=${SIGV4_PROXY_IMAGE}" \
  --set "image.repository=${SIGV4_INJECT_CONTROLLER_IMAGE%%@*}" \
  --set "image.tag=@${SIGV4_INJECT_CONTROLLER_IMAGE#*@}" > "$WORK/all.yaml"

# 차트가 image: repo:tag 로 조립하므로 digest 지정 시 'repo:@sha256:...' 가 됩니다. 교정합니다.
sed -i 's|:@sha256:|@sha256:|' "$WORK/all.yaml"

# 문서 단위로 분리: MutatingWebhookConfiguration 만 따로 뺍니다
awk 'BEGIN{RS="\n---\n"} /kind: MutatingWebhookConfiguration/{print "---\n"$0 > "'"$WORK"'/webhook.yaml"; next} {print "---\n"$0 > "'"$WORK"'/rest.yaml"}' "$WORK/all.yaml"

echo "1) 컨트롤러 리소스 적용 (웹훅 설정 제외)"
kubectl apply -f "$WORK/rest.yaml"
kubectl -n "$NS" rollout status "deploy/${NAME}-webhook-deployment" --timeout=180s

echo "2) 웹훅 설정에 안전장치 삽입 후 적용"
#   - failurePolicy: Ignore   → 컨트롤러 장애가 Pod 생성을 막지 않도록
#   - namespaceSelector       → 라벨이 붙은 네임스페이스만 대상
#   - admissionReviewVersions → v1 을 우선 포함 (차트는 v1beta1 만 지정)
#
# 차트 버전이 바뀌어 앵커 문자열이 달라지면 패치가 조용히 미적용되고
# failurePolicy 가 기본값 Fail 로 돌아가 데드락 위험이 되살아납니다.
# 따라서 치환 성공을 검증하고, 실패하면 즉시 중단합니다.
python3 - "$WORK/webhook.yaml" <<'PY'
import sys

path = sys.argv[1]
src = open(path).read()

patches = [
    (
        "    sideEffects: None",
        """    failurePolicy: Ignore
    namespaceSelector:
      matchLabels:
        sigv4-proxy-injection: enabled
    sideEffects: None""",
        "failurePolicy + namespaceSelector",
    ),
    (
        "    admissionReviewVersions:\n    - v1beta1",
        "    admissionReviewVersions:\n    - v1\n    - v1beta1",
        "admissionReviewVersions",
    ),
]

out = src
for anchor, replacement, label in patches:
    if anchor not in out:
        sys.exit(
            f"ERROR: 웹훅 패치 앵커를 찾지 못했습니다 ({label}).\n"
            f"       차트 구조가 변경된 것으로 보입니다. 앵커: {anchor!r}\n"
            f"       install-controller.sh 의 패치 로직을 갱신하세요."
        )
    out = out.replace(anchor, replacement, 1)

# 결과 검증 — 의도한 필드가 실제로 들어갔는지 확인
required = [
    "failurePolicy: Ignore",
    "sigv4-proxy-injection: enabled",
    "    - v1\n",
]
missing = [r for r in required if r not in out]
if missing:
    sys.exit(f"ERROR: 패치 후 검증 실패. 누락: {missing}")

open(path, "w").write(out)
print("   패치 적용 확인: failurePolicy=Ignore, namespaceSelector, admissionReviewVersions v1")
PY
kubectl apply -f "$WORK/webhook.yaml"

# 클러스터에 반영된 실제 값으로 2차 검증 (apply 후 상태 확인)
ACTUAL_FP="$(kubectl get mutatingwebhookconfiguration "${NAME}-webhook-config" \
  -o jsonpath='{.webhooks[0].failurePolicy}')"
ACTUAL_NS="$(kubectl get mutatingwebhookconfiguration "${NAME}-webhook-config" \
  -o jsonpath='{.webhooks[0].namespaceSelector.matchLabels.sigv4-proxy-injection}')"
if [ "$ACTUAL_FP" != "Ignore" ] || [ "$ACTUAL_NS" != "enabled" ]; then
  echo "ERROR: 클러스터에 반영된 웹훅 설정이 기대와 다릅니다" >&2
  echo "       failurePolicy=$ACTUAL_FP (기대 Ignore), namespaceSelector=$ACTUAL_NS (기대 enabled)" >&2
  echo "       이 상태는 클러스터 전체 Pod 생성을 막을 수 있습니다. 즉시 확인하세요." >&2
  exit 1
fi

echo
echo "적용된 웹훅 설정:"
kubectl get mutatingwebhookconfiguration "${NAME}-webhook-config" \
  -o jsonpath='{range .webhooks[*]}  failurePolicy={.failurePolicy}{"\n"}  namespaceSelector={.namespaceSelector}{"\n"}  admissionReviewVersions={.admissionReviewVersions}{"\n"}  rules={.rules}{"\n"}{end}'
echo
cat <<EOF
주입 대상 네임스페이스에 라벨을 붙이세요:
  kubectl label ns <namespace> sigv4-proxy-injection=enabled --overwrite

Pod(또는 Deployment 의 pod template)에 어노테이션을 넣으면 사이드카가 주입됩니다:
  sidecar.aws.signing-proxy/inject: "true"
  sidecar.aws.signing-proxy/host: "<Lattice 도메인>"
  sidecar.aws.signing-proxy/name: "vpc-lattice-svcs"
  sidecar.aws.signing-proxy/region: "${AWS_REGION}"
  sidecar.aws.signing-proxy/unsigned-payload: "true"
  sidecar.aws.signing-proxy/upstream-url-scheme: "http"

⚠ 주입되는 프록시는 :${SIGV4_INJECT_PROXY_PORT} 에서 듣습니다(컨트롤러 소스 하드코딩).
  앱은 http://localhost:${SIGV4_INJECT_PROXY_PORT} 로 호출해야 합니다.
  수동 사이드카 템플릿은 8080 을 쓰므로 두 방식을 섞을 때 주의하세요.
EOF
