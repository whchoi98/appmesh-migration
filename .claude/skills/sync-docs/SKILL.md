# Sync Docs Skill

Synchronize project documentation with current code state.

## Actions

### 1. Quality Assessment
Score each CLAUDE.md file (0-100) across:
- Commands/workflows (20 pts)
- Architecture clarity (20 pts)
- Non-obvious patterns (15 pts)
- Conciseness (15 pts)
- Currency (15 pts)
- Actionability (15 pts)

Apply anti-pattern deductions:
- Over 500 lines (-15)
- Vague instructions (-10)
- Duplicated docs (-10)
- No test guidance (-10)
- Contains secrets (-20)

Output quality report with grades (A-F) before making changes.

### 2. Root CLAUDE.md Sync
- Update Overview, Tech Stack, Conventions, Key Commands
- Verify commands are copy-paste ready against actual scripts

### 3. Architecture Doc Sync
- Update docs/architecture.md to reflect current system structure
- 특히 blue/green 전환 상태, Gateway 리스너 구성, 신규 Phase 반영

### 4. Module CLAUDE.md Audit
- Scan appmesh/ lattice/ bluegreen/ sigv4-inject/ scripts/
- Create CLAUDE.md for modules missing one
- Update existing module CLAUDE.md files if out of date

### 5. ADR and Runbook Audit
- Check recent commits for undocumented architectural decisions
- Verify runbook coverage against project characteristics
- Flag stale ADRs and outdated runbooks

### 6. README.md Sync
- README.md 는 실행 런북이다 — 파일 구성 트리와 Phase 절차가 실제와 일치하는지만 검증하고
  구조를 함부로 재작성하지 않는다
- docs/reference/ 의 Code Pointers 경로 실재 여부 점검

### 7. Report
Output before/after quality scores, anti-patterns detected, and list of all changes.
