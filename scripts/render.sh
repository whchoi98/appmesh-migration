#!/usr/bin/env bash
# *.yaml.tpl → rendered/*.yaml 렌더링
#
#   bash scripts/render.sh              # 전체 렌더링
#   ENV_FILE=.env.prod bash scripts/render.sh
#
# 산출물은 rendered/ 아래에 원본과 같은 디렉터리 구조로 생성됩니다.
#   kubectl apply -f rendered/appmesh/00-mesh.yaml
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

command -v envsubst >/dev/null || { echo "ERROR: envsubst 가 없습니다 (yum install gettext)" >&2; exit 1; }

OUT_DIR="$PROJECT_ROOT/rendered"

# FRONTEND_IAM_ROLE_ARN 이 비어 있으면 클러스터에서 조회 시도.
# 클러스터가 아직 없는 단계(Phase 0)에서는 플레이스홀더로 두고 넘어갑니다.
if [ -z "${FRONTEND_IAM_ROLE_ARN:-}" ]; then
  if FRONTEND_IAM_ROLE_ARN="$(resolve_frontend_role_arn)"; then
    export FRONTEND_IAM_ROLE_ARN
    echo "info: FRONTEND_IAM_ROLE_ARN 자동 조회 → $FRONTEND_IAM_ROLE_ARN"
  else
    export FRONTEND_IAM_ROLE_ARN="ROLE_ARN_NOT_RESOLVED_YET"
    echo "warn: frontend SA 를 찾지 못했습니다. 04-iamauthpolicy.yaml 은" >&2
    echo "warn: IRSA 생성 후 다시 렌더링해야 합니다." >&2
  fi
fi

# sigv4-proxy 의 --host 에 넣을 대상. Route 생성 후에만 확정됩니다.
if [ -z "${BACKEND_ENDPOINT:-}" ]; then
  if BACKEND_ENDPOINT="$(resolve_httproute_domain "$APP_NAMESPACE" backend)"; then
    export BACKEND_ENDPOINT
    echo "info: BACKEND_ENDPOINT 자동 조회 → $BACKEND_ENDPOINT"
  else
    export BACKEND_ENDPOINT="ENDPOINT_NOT_RESOLVED_YET"
    echo "warn: ${APP_NAMESPACE} HTTPRoute/backend 미존재 — lattice/03 은 Route 생성 후 재렌더링" >&2
  fi
fi

# green 스택용 값 — 리소스 생성 순서상 나중에 확정되므로 같은 방식으로 자동 조회
if [ -z "${GREEN_FRONTEND_IAM_ROLE_ARN:-}" ]; then
  if GREEN_FRONTEND_IAM_ROLE_ARN="$(resolve_sa_role_arn "$GREEN_NAMESPACE" frontend)"; then
    export GREEN_FRONTEND_IAM_ROLE_ARN
    echo "info: GREEN_FRONTEND_IAM_ROLE_ARN 자동 조회 → $GREEN_FRONTEND_IAM_ROLE_ARN"
  else
    export GREEN_FRONTEND_IAM_ROLE_ARN="GREEN_ROLE_ARN_NOT_RESOLVED_YET"
    echo "warn: ${GREEN_NAMESPACE}/frontend SA 미존재 — bluegreen/05 는 IRSA 생성 후 재렌더링" >&2
  fi
fi

if [ -z "${CLUSTER_DNS_IP:-}" ]; then
  if CLUSTER_DNS_IP="$(resolve_cluster_dns_ip)"; then
    export CLUSTER_DNS_IP
    echo "info: CLUSTER_DNS_IP 자동 조회 → $CLUSTER_DNS_IP"
  else
    export CLUSTER_DNS_IP="10.100.0.10"
    echo "warn: kube-dns 조회 실패 — CLUSTER_DNS_IP 기본값 10.100.0.10 사용" >&2
  fi
fi

if [ -z "${GREEN_BACKEND_TLS_ENDPOINT:-}" ]; then
  if GREEN_BACKEND_TLS_ENDPOINT="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend-tls)"; then
    export GREEN_BACKEND_TLS_ENDPOINT
    echo "info: GREEN_BACKEND_TLS_ENDPOINT 자동 조회 → $GREEN_BACKEND_TLS_ENDPOINT"
  else
    export GREEN_BACKEND_TLS_ENDPOINT="GREEN_TLS_ENDPOINT_NOT_RESOLVED_YET"
    echo "warn: ${GREEN_NAMESPACE} HTTPRoute/backend-tls 미존재 — 07 의 검증 클라이언트는 Route 생성 후 재렌더링" >&2
  fi
fi

if [ -z "${GREEN_BACKEND_ENDPOINT:-}" ]; then
  if GREEN_BACKEND_ENDPOINT="$(resolve_httproute_domain "$GREEN_NAMESPACE" backend)"; then
    export GREEN_BACKEND_ENDPOINT
    echo "info: GREEN_BACKEND_ENDPOINT 자동 조회 → $GREEN_BACKEND_ENDPOINT"
  else
    export GREEN_BACKEND_ENDPOINT="GREEN_ENDPOINT_NOT_RESOLVED_YET"
    echo "warn: ${GREEN_NAMESPACE} HTTPRoute/backend 미존재 — bluegreen/04 는 Route 생성 후 재렌더링" >&2
  fi
fi

# 생성물 디렉터리만 초기화 (경로 고정 — 변수 오염으로 인한 오삭제 방지)
[ "$OUT_DIR" = "$PROJECT_ROOT/rendered" ] || { echo "ERROR: OUT_DIR 경로 이상" >&2; exit 1; }
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

count=0
while IFS= read -r tpl; do
  rel="${tpl#"$PROJECT_ROOT"/}"
  dest="$OUT_DIR/${rel%.tpl}"
  mkdir -p "$(dirname "$dest")"
  envsubst "$SUBST_VARS" < "$tpl" > "$dest"

  # 치환되지 않은 변수가 남으면 배포 사고로 이어지므로 즉시 실패
  if grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' "$dest" >/dev/null; then
    echo "ERROR: 미치환 변수가 남았습니다 — $rel" >&2
    grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' "$dest" >&2
    echo "       .env 에 해당 키를 추가하세요." >&2
    exit 1
  fi

  echo "  $rel  →  rendered/${rel%.tpl}"
  count=$((count + 1))
done < <(find "$PROJECT_ROOT" -name '*.yaml.tpl' -not -path "$OUT_DIR/*" | sort)

echo "완료: ${count}개 파일 렌더링 (env: ${ENV_FILE#"$PROJECT_ROOT"/})"
