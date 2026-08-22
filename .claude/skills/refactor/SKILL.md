# Refactor Skill

Refactor existing code to improve quality without changing behavior.

## Principles
- Improve structure without changing behavior
- Single Responsibility Principle (SRP)
- Remove duplicate code (DRY) — 공용 로직은 scripts/env.sh 로 승격 (예: resolve_* 헬퍼)
- Small, incremental steps with verification

## Process

### 1. Analysis
- Identify the target code and its tests
- Map all callers and dependencies (env.sh 를 source 하는 스크립트 전체)
- Confirm test coverage exists (suggest adding tests first if not)

### 2. Plan
Present the refactoring plan to the user:
- What will change
- What will NOT change (behavior preservation)
- Risk assessment (low/medium/high)

### 3. Execute
- Make changes in small, verifiable steps
- Run `bash -n` and `bash tests/run-all.sh` after each step
- Keep commits atomic

### 4. Verify
- Confirm all existing tests pass
- Verify no behavior changes — dry-run(계획) 모드 출력이 리팩토링 전후 동일한지 비교
- Check that the refactoring achieved its goal
