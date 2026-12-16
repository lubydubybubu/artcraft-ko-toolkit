#!/bin/bash
# Commit and push a patch repo (or this toolkit) to a GitHub repo (created private; change visibility deliberately) after a secret scan.
# Usage: publish.sh LOCAL_REPO_DIR GITHUB_REPO_NAME "commit message"
set -euo pipefail
DIR=$1; NAME=$2; MSG=$3
GH=${GH:-gh}; GITLEAKS=${GITLEAKS:-gitleaks}
cd "$DIR"
[ -d .git ] || git init -q -b main
git config user.name >/dev/null || git config user.name "${GIT_AUTHOR_NAME:-Hermes Assistant}"
git config user.email >/dev/null || git config user.email "${GIT_AUTHOR_EMAIL:-hermes@localhost}"
"$GITLEAKS" dir . --no-banner --redact -v >/dev/null   # non-zero exit = finding -> abort (set -e)
OWNER=$("$GH" api user --jq .login)
# refuse to publish anywhere but $OWNER/$NAME from main, before anything is committed or pushed
BRANCH=$(git symbolic-ref --short -q HEAD || true)
[ "$BRANCH" = main ] || { echo "REFUSED: on branch '${BRANCH:-detached}', publish from main" >&2; exit 1; }
git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$OWNER/$NAME.git"
# check every effective push destination (pushurl/url, after insteadOf rewrites): exactly one, and it is $OWNER/$NAME.
# Never print the URL itself: it may carry credentials.
URLS=$(git remote get-url --push --all origin) || { echo "REFUSED: cannot read origin push URL" >&2; exit 1; }
[ "$(printf '%s\n' "$URLS" | wc -l)" -eq 1 ] || { echo "REFUSED: origin has several push URLs, expected only github.com/$OWNER/$NAME" >&2; exit 1; }
case "${URLS,,}" in
  "https://github.com/${OWNER,,}/${NAME,,}"|"https://github.com/${OWNER,,}/${NAME,,}.git"|\
  "git@github.com:${OWNER,,}/${NAME,,}"|"git@github.com:${OWNER,,}/${NAME,,}.git"|\
  "ssh://git@github.com/${OWNER,,}/${NAME,,}"|"ssh://git@github.com/${OWNER,,}/${NAME,,}.git") ;;
  *) echo "REFUSED: origin push URL is not github.com/$OWNER/$NAME" >&2; exit 1 ;;
esac
git add -A
if git diff --cached --quiet; then
  # nothing new to commit; still push if an earlier run committed but failed to publish
  git rev-parse -q --verify HEAD >/dev/null || { echo "no change"; exit 0; }
else
  git commit -q -m "$MSG"
fi
if ! "$GH" repo view "$OWNER/$NAME" >/dev/null 2>&1; then
  "$GH" repo create "$OWNER/$NAME" --private --description "Korean (ko) UI patch / tooling for storytold ArtCraft apps" >/dev/null
fi
"$GH" auth setup-git >/dev/null 2>&1 || true
git push -q -u origin main
LOCAL=$(git rev-parse HEAD); REMOTE=$("$GH" api "repos/$OWNER/$NAME/commits/main" --jq .sha)
[ "$LOCAL" = "$REMOTE" ] && echo "pushed $OWNER/$NAME ${LOCAL:0:8} (remote verified)" || { echo "REMOTE MISMATCH $REMOTE"; exit 1; }
