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
set -eu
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
  'sb_publishable_[A-Za-z0-9_-]{20,}'
  '^\+[[:space:]]*(storePassword|keyPassword)=[^[:space:]"'"'"'($][^[:space:]]*'
  'ANDROID_KEYSTORE_BASE64[[:space:]]*[:=][[:space:]]*[A-Za-z0-9+/=]{40,}'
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
  'Supabase publishable key (sb_publishable_)'
  'key.properties password'
  'base64 keystore blob'
  'JWT'
  'private key block'
)

failures=0
# Fail closed (audit F-40): any git error aborts the scan with a
# failure instead of silently skipping a commit. -m makes merge
# commits show their diff against each parent, so a secret that
# only entered through a merge is still scanned.
commits=$(git rev-list --all)
for commit in $commits; do
  diff=$(git show -m --format= -U0 "$commit" -- . ':!.env.example')
  [ -z "$diff" ] && continue
  for i in "${!patterns[@]}"; do
    if [ "${names[$i]}" = 'JWT' ]; then
      # One known fake anon test JWT was committed as a literal
      # before F-40 (now built at runtime in test_helpers.ts).
      # Allowlist it by SHA-256 hash only: any OTHER JWT-shaped
      # token in history still fails. Values never printed.
      candidates=$(printf '%s' "$diff" | grep -o -E -e "${patterns[$i]}" || true)
      for candidate in $candidates; do
        hash=$(printf '%s' "$candidate" | sha256sum | cut -d' ' -f1)
        if [ "$hash" != 'bf2990cc88ac896d714944594de43d5489b560e42db2c6d7122ef4152a07ab68' ]; then
          echo "SECRET IN HISTORY: JWT pattern matched in commit $commit (value not printed)."
          failures=1
        fi
      done
    elif printf '%s' "$diff" | grep -q -E -e "${patterns[$i]}"; then
      echo "SECRET IN HISTORY: ${names[$i]} pattern matched in commit $commit (value not printed)."
      failures=1
    fi
  done
done

tracked_ever=$(git log --all --pretty=format: --name-only | sort -u)
if printf '%s\n' "$tracked_ever" | grep -q -E -i '\.(keystore|jks|p12|pfx)$|(^|/)key\.properties$'; then
  echo 'SECRET IN HISTORY: signing material file was tracked at some commit (filenames not printed).'
  failures=1
fi

if [ "$failures" -ne 0 ]; then
  echo 'History secret scan FAILED: a likely secret exists in git history.'
  echo 'Rotate the credential first, then rewrite history to remove it, and re-run.'
  exit 1
fi
echo 'History secret scan clean.'
