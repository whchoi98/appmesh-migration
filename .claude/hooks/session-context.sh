#!/bin/bash
# Load project context at Claude Code session start.
# Outputs key project information for immediate context.

echo "=== Project Context ==="
echo "Project: $(basename "$(pwd)") (App Mesh -> VPC Lattice 마이그레이션 랩, bash + K8s 매니페스트)"

# 환경 파일 상태 (값은 출력하지 않는다 — 계정/VPC ID 등 민감)
if [ -f ".env" ]; then
    echo "Env: .env 있음 ($(grep -cE '^[A-Za-z_]+=' .env 2>/dev/null)개 키)"
else
    echo "Env: .env 없음 — 'cp .env.example .env' 후 값 채우기"
fi

# 렌더 산출물 상태
if [ -d "rendered" ]; then
    TPL_COUNT=$(find . -name '*.yaml.tpl' -not -path './rendered/*' 2>/dev/null | wc -l | tr -d ' ')
    RENDERED_COUNT=$(find rendered -name '*.yaml' 2>/dev/null | wc -l | tr -d ' ')
    echo "Rendered: ${RENDERED_COUNT}/${TPL_COUNT} (템플릿 대비)"
else
    echo "Rendered: 없음 — 'bash scripts/render.sh' 필요"
fi

# Recent activity
LAST_COMMIT=$(git log -1 --format="%h %s (%cr)" 2>/dev/null)
[ -n "$LAST_COMMIT" ] && echo "Last commit: $LAST_COMMIT"

# Branch info
BRANCH=$(git branch --show-current 2>/dev/null)
[ -n "$BRANCH" ] && echo "Branch: $BRANCH"

# Uncommitted changes
CHANGES=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
[ "$CHANGES" -gt 0 ] && echo "Uncommitted changes: $CHANGES file(s)"

# Documentation status
CLAUDE_COUNT=$(find . -name "CLAUDE.md" -not -path "./.git/*" 2>/dev/null | wc -l | tr -d ' ')
echo "CLAUDE.md files: $CLAUDE_COUNT"

echo "======================"
