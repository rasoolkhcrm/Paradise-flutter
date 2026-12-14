#!/usr/bin/env bash
# History-aware secret scan (R-357, audit Batch 2 item 5).
#
# The tracked-file grep in CI only sees the current tree: a
# secret committed and later removed still lives in git history
# and, in this PUBLIC repo (D-011), is public forever. This
# script scans the diff of EVERY commit for the same tight
# token patterns and fails loudly when one matches.
#
# Values are NEVER printed: the report names only the pattern
# and the commit, so the CI log itself cannot leak the secret.
# .env.example is excluded (fake values by design).
#
# Usage: secret-history-scan.sh [repo-dir]
# Needs full history: check out with fetch-depth: 0.
set -u
cd "${1:-.}"

patterns=(
  'AKIA[0-9A-Z]{16}'
  'ghp_[A-Za-z0-9]{36}'
  'github_pat_[A-Za-z0-9_]{22,}'
  'xox[baprs]-[A-Za-z0-9-]{10,}'
  'sk-[A-Za-z0-9]{20,}'
  'AIza[0-9A-Za-z_-]{35}'
  'sbp_[A-Za-z0-9]{20,}'
  'sb_secret_[A-Za-z0-9_-]{20,}'
  'eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'
  '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
)
names=(
  'AWS access key id'
  'GitHub personal access token (classic)'
  'GitHub personal access token (fine-grained)'
  'Slack token'
  'sk- API key'
  'Google API key'
  'Supabase personal access token (sbp_)'
  'Supabase secret key (sb_secret_)'
  'JWT'
  'private key block'
)

failures=0
for commit in $(git rev-list --all); do
  diff=$(git show --format= -U0 "$commit" -- . ':!.env.example' 2>/dev/null) || continue
  [ -z "$diff" ] && continue
  for i in "${!patterns[@]}"; do
    if printf '%s' "$diff" | grep -q -E -e "${patterns[$i]}"; then
      echo "SECRET IN HISTORY: ${names[$i]} pattern matched in commit $commit (value not printed)."
      failures=1
    fi
  done
done

if [ "$failures" -ne 0 ]; then
  echo 'History secret scan FAILED: a likely secret exists in git history.'
  echo 'Rotate the credential first, then rewrite history to remove it, and re-run.'
  exit 1
fi
echo 'History secret scan clean.'
