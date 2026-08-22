# Code Review Skill

Review changed code with confidence-based scoring to filter false positives.

## Review Scope

By default, review unstaged changes from `git diff`. The user may specify different files or scope.

## Review Criteria

### Project Guidelines Compliance
- `*.yaml.tpl` 템플릿 규약: 환경값은 `${VAR}` 로만, `.env.example`/`env.sh` REQUIRED_VARS 동기화
- 상태 변경 스크립트의 dry-run + `--apply` 패턴 준수
- `Gateway` 단일 정의 원칙 (lattice/01 외 재정의 금지)
- kubectl watch 명령(wait/rollout)에 `--request-timeout` 금지
- Naming conventions from CLAUDE.md

### Bug Detection
- bash: `set -e` 상호작용, 파이프라인 실패, 미인용 변수, jsonpath 후행 공백
- K8s: 플레이스홀더(`*_NOT_RESOLVED_YET`)가 apply 경로에 유입되는지
- Security vulnerabilities (IAM 과대 권한, 시크릿 하드코딩)
- Race conditions (컨트롤러 비동기 reconcile 을 기다리지 않는 검증)

### Code Quality
- Code duplication and unnecessary complexity
- Missing critical error handling
- Test coverage gaps (tests/run-all.sh 에 대응 테스트 존재 여부)

## Confidence Scoring

Rate each issue 0-100:
- **0-24**: Likely false positive or pre-existing issue. Do not report.
- **25-49**: Might be real but possibly a nitpick. Do not report.
- **50-74**: Real issue but minor. Report only if critical.
- **75-89**: Verified real issue, important. Report with fix suggestion.
- **90-100**: Confirmed critical issue. Must report.

**Only report issues with confidence >= 75.**

## Output Format

For each issue:
### [CRITICAL|IMPORTANT] <issue title> (confidence: XX)
**File:** `path/to/file.ext:line`
**Issue:** Clear description of the problem
**Guideline:** Reference to CLAUDE.md rule or security standard
**Fix:** Concrete code suggestion

If no high-confidence issues found, confirm code meets standards with brief summary.
