#!/bin/bash
# True positive / false positive tests for secret-scan.sh patterns.
# Important: construct sensitive-looking tokens at runtime via string
# concatenation to avoid triggering GitHub Push Protection.

# --- True positives (MUST match) ---
assert_grep_match "TP: AWS Access Key ID" 'AKIA[0-9A-Z]{16}' "AKIAIOSFODNN7EXAMPLE"

SLACK_PREFIX="xoxb-"
SLACK_BODY="123456789012-1234567890123-abcdef"
assert_grep_match "TP: Slack Bot Token" 'xoxb-[0-9]+-[A-Za-z0-9]+' "${SLACK_PREFIX}${SLACK_BODY}"

GH_PREFIX="ghp_"
GH_BODY="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghij"
assert_grep_match "TP: GitHub PAT" 'ghp_[A-Za-z0-9]{36}' "${GH_PREFIX}${GH_BODY}"

# 패턴이 '-' 로 시작하면 grep 이 옵션으로 해석하므로 dash 없는 부분식으로 검증
PEM_HEAD="-----BEGIN RSA "
PEM_TAIL="PRIVATE KEY-----"
assert_grep_match "TP: PEM private key header" 'BEGIN (RSA |EC )?PRIVATE KEY' "${PEM_HEAD}${PEM_TAIL}"

assert_grep_match "TP: Password assignment" 'password\s*[:=]\s*["\x27][^"\x27]{8,}' 'password = "supersecret123"'

# --- False positives (must NOT match) ---
assert_grep_no_match "FP: Normal base64" 'AKIA[0-9A-Z]{16}' "dGhpcyBpcyBhIHRlc3Q="
assert_grep_no_match "FP: Empty password" 'password\s*[:=]\s*["\x27][^"\x27]{8,}' 'password = ""'
assert_grep_no_match "FP: Lattice domain (not a key)" 'AKIA[0-9A-Z]{16}' "backend-demo-green.vpc-lattice-svcs.ap-northeast-2.on.aws"
assert_grep_no_match "FP: env placeholder" 'api[_-]?key\s*[:=]\s*["\x27][^"\x27]{8,}' 'API_KEY=""'

# --- 계정/VPC ID 는 시크릿 패턴이 아님 (이 랩은 리소스 식별자만 다룸) ---
assert_grep_no_match "FP: AWS account id (identifier, not secret)" 'AKIA[0-9A-Z]{16}' "061525506239"
