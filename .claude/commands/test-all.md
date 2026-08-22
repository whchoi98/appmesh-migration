---
description: Execute the full test suite and report results
allowed-tools: Read, Bash(bash tests/run-all.sh:*), Bash(bash -n:*), Bash(bash scripts/render.sh:*), Glob
---

# Test All

Execute the full test suite for this project (bash 하네스 테스트 + 렌더링 스모크).

## Step 1: Run Harness Tests

```bash
bash tests/run-all.sh
```

## Step 2: Syntax Check All Scripts

```bash
for f in scripts/*.sh appmesh/*.sh lattice/*.sh bluegreen/*.sh sigv4-inject/*.sh; do
  bash -n "$f" || echo "SYNTAX FAIL: $f"
done
```

## Step 3: Render Smoke Test (requires .env)

```bash
bash scripts/render.sh   # 미치환 변수 검사 포함 — 실패 시 어떤 키가 빠졌는지 출력됨
```

## Step 4: Report

Present:
- Total tests run, passed, failed, skipped
- Failed test details with file paths and error messages
- Suggest fixes for failing tests if the cause is apparent

## Error Recovery

### If test runner itself fails
```bash
bash -n tests/run-all.sh          # Check syntax
ls -la tests/**/*.sh              # Check permissions
chmod +x tests/**/*.sh            # Fix permissions
```

### Common failure categories and fixes

| Failure Pattern | Likely Cause | Fix |
|---|---|---|
| "file not found" | Missing file after restructure | Create file or update test |
| "invalid JSON" | Malformed settings.json | `python3 -m json.tool <file>` |
| "not executable" | Permission reset by git | `chmod +x` on affected files |
| "bash syntax error" | Bad edit in script | `bash -n <file>` to locate error |
| "미치환 변수" (render) | .env 에 키 누락 | `.env.example` 과 대조해 키 추가 |

### If many tests fail at once
Likely a structural change broke multiple assumptions:
1. `git log -1` — what was the last change?
2. `git diff HEAD~1` — what specifically changed?
3. Fix the root cause, not individual tests
