#!/bin/bash
# Validates project structure integrity for the App Mesh -> Lattice migration lab.

# --- Manifest validation ---
assert_json_valid "settings.json is valid JSON" ".claude/settings.json"
assert_json_valid ".mcp.json is valid JSON" ".mcp.json"

# --- File existence ---
assert_file_exists "Root CLAUDE.md" "CLAUDE.md"
assert_file_exists "docs/architecture.md" "docs/architecture.md"
assert_file_exists "docs/migration-procedure.md" "docs/migration-procedure.md"
assert_file_exists "docs/onboarding.md" "docs/onboarding.md"
assert_file_exists "ADR template" "docs/decisions/.template.md"
assert_file_exists "Runbook: bluegreen-cutover" "docs/runbooks/bluegreen-cutover.md"
assert_file_exists "Reference index" "docs/reference/INDEX.md"
for layer in infrastructure iac security; do
    assert_file_exists "Reference layer: $layer" "docs/reference/$layer.md"
done
assert_file_exists "README (기존 런북, 보존)" "README.md"
assert_file_exists "MIGRATION-GUIDE (실측 가이드)" "MIGRATION-GUIDE.md"
assert_file_exists ".env.example" ".env.example"

# --- Module CLAUDE.md ---
for mod in appmesh lattice bluegreen sigv4-inject scripts; do
    assert_file_exists "Module CLAUDE.md: $mod" "$mod/CLAUDE.md"
done

# --- Script validation (프로젝트 운영 스크립트 전체) ---
PROJECT_SCRIPTS=(
    scripts/env.sh scripts/render.sh scripts/migrate.sh scripts/rollback.sh
    scripts/migration-dashboard.sh scripts/grant-lattice-invoke.sh
    scripts/measure-cutover.sh
    scripts/setup.sh scripts/install-hooks.sh
    bluegreen/switch-edge.sh bluegreen/create-green-irsa.sh bluegreen/create-backend-tls-cert.sh
    appmesh/install-controller.sh appmesh/create-irsa.sh
    lattice/install-controller.sh
    sigv4-inject/install-controller.sh sigv4-inject/check-injection.sh
)
for s in "${PROJECT_SCRIPTS[@]}"; do
    assert_bash_syntax "valid bash: $s" "$s"
done
assert_file_executable "setup.sh is executable" "scripts/setup.sh"
assert_file_executable "migrate.sh is executable" "scripts/migrate.sh"
assert_file_executable "rollback.sh is executable" "scripts/rollback.sh"
assert_file_executable "migration-dashboard.sh is executable" "scripts/migration-dashboard.sh"

# --- Command frontmatter ---
for cmd in review test-all deploy; do
    CMD_CONTENT=$(cat ".claude/commands/$cmd.md")
    assert_contains "Command $cmd: has frontmatter" "$CMD_CONTENT" "description:"
    assert_contains "Command $cmd: has allowed-tools" "$CMD_CONTENT" "allowed-tools:"
done

# --- CLAUDE.md content (use grep -F for fixed string matching) ---
SECTIONS=("Overview" "Tech Stack" "Project Structure" "Conventions" "Key Commands" "Auto-Sync Rules")
for section in "${SECTIONS[@]}"; do
    grep -qF "## $section" CLAUDE.md && pass "CLAUDE.md: has $section" || fail "CLAUDE.md: has $section" "not found"
done

# --- .gitignore 안전 항목 ---
GITIGNORE=$(cat .gitignore)
assert_contains ".gitignore: .env excluded" "$GITIGNORE" "^.env$"
assert_contains ".gitignore: rendered/ excluded" "$GITIGNORE" "rendered/"
assert_contains ".gitignore: logs excluded" "$GITIGNORE" "\*.log"
assert_contains ".gitignore: settings.local.json excluded" "$GITIGNORE" "settings.local.json"

# --- 환경변수 커버리지: 템플릿의 \${VAR} 는 모두 .env.example 에 존재해야 함 ---
MISSING_KEYS=""
TPL_VARS=$(grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' --include='*.yaml.tpl' . 2>/dev/null \
    | tr -d '${}' | sort -u)
for v in $TPL_VARS; do
    grep -qE "^${v}=" .env.example || MISSING_KEYS="$MISSING_KEYS $v"
done
if [ -z "$MISSING_KEYS" ]; then
    pass "env coverage: all template vars in .env.example"
else
    fail "env coverage: all template vars in .env.example" "missing:$MISSING_KEYS"
fi
