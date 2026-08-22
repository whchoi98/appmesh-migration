#!/usr/bin/env bash
# .env 로딩 + 필수값 검증 공용 모듈. 다른 스크립트에서 source 해서 씁니다.
#
#   source "$(dirname "$0")/../scripts/env.sh"
#
# 제공하는 것:
#   - .env 의 모든 KEY 를 환경변수로 export
#   - ENV_KEYS       : .env 에 정의된 키 목록 (공백 구분)
#   - SUBST_VARS     : envsubst 치환 allowlist ('${A} ${B} ...')
#   - PROJECT_ROOT   : 리포지토리 루트 절대경로
#   - resolve_frontend_role_arn : FRONTEND_IAM_ROLE_ARN 자동 조회

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$PROJECT_ROOT/.env}"

_env_die() { echo "ERROR: $*" >&2; exit 1; }

[ -f "$ENV_FILE" ] || _env_die "$ENV_FILE 가 없습니다. 'cp .env.example .env' 후 값을 채우세요."

# 주석/빈 줄을 제외한 모든 줄이 KEY=VALUE 형식인지 확인 (오타로 인한 조용한 실패 방지)
_bad_lines="$(grep -nE '^[[:space:]]*[^#[:space:]]' "$ENV_FILE" \
  | grep -vE '^[0-9]+:[A-Za-z_][A-Za-z0-9_]*=' || true)"
if [ -n "$_bad_lines" ]; then
  echo "ERROR: $ENV_FILE 에 KEY=VALUE 형식이 아닌 줄이 있습니다:" >&2
  echo "$_bad_lines" >&2
  exit 1
fi
unset _bad_lines

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

ENV_KEYS="$(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$ENV_FILE" | tr -d '=' | sort -u | tr '\n' ' ')"

# envsubst 는 allowlist 를 주지 않으면 매니페스트의 모든 $... 를 건드립니다.
# .env 에 있는 키만 치환 대상으로 제한합니다.
SUBST_VARS=""
for _k in $ENV_KEYS; do SUBST_VARS+="\${$_k} "; done
unset _k

# FRONTEND_IAM_ROLE_ARN 은 클러스터 생성 후에야 확정되므로 별도 처리
REQUIRED_VARS="
AWS_ACCOUNT_ID AWS_REGION
CLUSTER_NAME K8S_VERSION NODEGROUP_NAME NODE_INSTANCE_TYPE NODE_VOLUME_SIZE
NODE_MIN_SIZE NODE_DESIRED_CAPACITY NODE_MAX_SIZE
VPC_ID AZ_A AZ_B SUBNET_ID_AZ_A SUBNET_ID_AZ_B
CLUSTER_ENDPOINT_PUBLIC_ACCESS CLUSTER_ENDPOINT_PRIVATE_ACCESS SECRETS_KMS_KEY_ARN
APP_NAMESPACE MESH_NAME CLOUDMAP_NAMESPACE
GREEN_NAMESPACE
LATTICE_SYSTEM_NAMESPACE SERVICE_NETWORK_NAME GATEWAY_CLASS_NAME
LATTICE_HTTP_PORT LATTICE_HTTPS_PORT LATTICE_TLS_PASSTHROUGH_PORT SIGV4_UPSTREAM_SCHEME
GATEWAY_API_VERSION GATEWAY_API_CHANNEL LATTICE_CHART_VERSION
LATTICE_CONTROLLER_POLICY_NAME
LATTICE_INVOKE_POLICY_NAME LATTICE_INVOKE_RESOURCE
SIGV4_INJECT_NAMESPACE SIGV4_INJECT_CHART_VERSION
SIGV4_INJECT_CONTROLLER_IMAGE SIGV4_INJECT_PROXY_PORT
SIGV4_PROXY_IMAGE NGINX_IMAGE REDIS_IMAGE CLIENT_IMAGE
TAG_ENVIRONMENT TAG_PROJECT
"
_missing=""
for _v in $REQUIRED_VARS; do
  [ -n "${!_v:-}" ] || _missing+=" $_v"
done
unset _v
[ -z "$_missing" ] || _env_die "다음 필수 변수가 비어 있습니다:$_missing"
unset _missing

# 다른 계정의 값이 섞여 들어오는 실수를 조기에 잡습니다.
case "$SECRETS_KMS_KEY_ARN" in
  arn:aws:kms:"$AWS_REGION":"$AWS_ACCOUNT_ID":key/*) ;;
  *) _env_die "SECRETS_KMS_KEY_ARN 이 AWS_REGION/AWS_ACCOUNT_ID 와 일치하지 않습니다: $SECRETS_KMS_KEY_ARN" ;;
esac

# frontend Pod 의 IAM Role ARN 을 SA 어노테이션에서 조회 (.env 에 값이 있으면 그대로 사용)
resolve_sa_role_arn() {
  local ns="$1" sa="$2" arn
  arn="$(kubectl --request-timeout=10s -n "$ns" get sa "$sa" \
    -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}' 2>/dev/null || true)"
  [ -n "$arn" ] || return 1
  echo "$arn"
}

resolve_frontend_role_arn() {
  if [ -n "${FRONTEND_IAM_ROLE_ARN:-}" ]; then
    echo "$FRONTEND_IAM_ROLE_ARN"; return 0
  fi
  resolve_sa_role_arn "$APP_NAMESPACE" frontend
}

# 클러스터 DNS(kube-dns) ClusterIP 조회
resolve_cluster_dns_ip() {
  local ip
  ip="$(kubectl --request-timeout=10s -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}' 2>/dev/null || true)"
  [ -n "$ip" ] || return 1
  echo "$ip"
}

# HTTPRoute 에 할당된 Lattice 도메인 조회 (Route 생성 후에만 값이 있음)
resolve_httproute_domain() {
  local ns="$1" route="$2" dns
  dns="$(kubectl --request-timeout=10s -n "$ns" get httproute "$route" \
    -o jsonpath='{.metadata.annotations.application-networking\.k8s\.aws/lattice-assigned-domain-name}' 2>/dev/null || true)"
  [ -n "$dns" ] || return 1
  echo "$dns"
}

# 현재 활성 edge pod 1개 조회 — Running 이면서 종료 예정(deletionTimestamp)이 아닌
# pod 중 가장 최근 생성된 것. rolling update 창에서 죽어가는 pod 를 잡는 사고 방지.
# (Terminating pod 도 status.phase 는 Running 이므로 field-selector 만으로는 부족)
resolve_edge_pod() {
  local line
  # deletionTimestamp 가 비면 후행 공백이 남으므로 awk 로 필드를 재구성해 정규화한다
  line="$(kubectl --request-timeout=10s -n bg-edge get pod -l app=edge \
    --field-selector=status.phase=Running \
    -o jsonpath='{range .items[*]}{.metadata.creationTimestamp} {.metadata.name} {.metadata.deletionTimestamp}{"\n"}{end}' \
    2>/dev/null | awk 'NF==2 {print $1, $2}' | sort | tail -1)"
  [ -n "$line" ] || return 1
  echo "${line##* }"
}