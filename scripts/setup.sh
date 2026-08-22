#!/bin/bash
# Project setup script for new developers.
# Usage: bash scripts/setup.sh

set -e

echo "=== Project Setup (App Mesh -> VPC Lattice 마이그레이션 랩) ==="

# Check prerequisites (이 프로젝트는 언어 런타임 대신 AWS/K8s 도구를 요구한다)
MISSING=0
for tool in git aws kubectl eksctl helm envsubst openssl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "MISSING: $tool"
        MISSING=1
    fi
done
if [ "$MISSING" -eq 1 ]; then
    echo "위 도구를 설치한 뒤 다시 실행하세요. (envsubst: yum install gettext)"
    exit 1
fi
echo "필수 도구 확인 완료"

# Setup environment
if [ -f ".env.example" ] && [ ! -f ".env" ]; then
    echo "Creating .env from .env.example..."
    cp .env.example .env
    echo "IMPORTANT: .env 에 계정/리전/VPC/서브넷/KMS 값을 채우세요"
fi

# Setup Claude hooks
if [ -d ".claude/hooks" ]; then
    chmod +x .claude/hooks/*.sh
    echo "Claude hooks configured"
fi

# Setup Git hooks
if [ -d ".git" ] && [ -f "scripts/install-hooks.sh" ]; then
    bash scripts/install-hooks.sh
fi

echo "=== Setup Complete ==="
echo "Next steps:"
echo "  1. Edit .env with your configuration"
echo "  2. bash scripts/render.sh              # 템플릿 렌더링"
echo "  3. Read CLAUDE.md / README.md / docs/onboarding.md"
echo "  4. bash scripts/migration-dashboard.sh # 클러스터 상태 확인 (읽기 전용)"
