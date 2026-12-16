#!/bin/bash
# Regression tests for the toolkit scripts. Needs bash and git only (gh/gitleaks are stubbed).
# Usage: tests/run.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
fail=0; ok() { echo "ok   $1"; }; ko() { echo "FAIL $1"; fail=1; }

# 1. every shell script parses
for f in "$ROOT"/linux-cross/*.sh "$ROOT"/publish.sh; do
  bash -n "$f" 2>/dev/null && ok "bash -n ${f#$ROOT/}" || ko "bash -n ${f#$ROOT/}"
done

# 2. build.ps1 hands cargo's exit code back to the caller
grep -qE '^exit \$code' "$ROOT/windows-native/build.ps1" && ok "build.ps1 exits with cargo's code" || ko "build.ps1 exits with cargo's code"

# 3. publish.sh with stubbed gh/gitleaks; pushes go to a local bare repo
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/gitleaks"
cat > "$WORK/bin/gh" <<'STUB'
#!/bin/sh
case "$1 $2" in
  "api user") echo testowner ;;
  "repo view") exit 0 ;;
  "auth setup-git") exit 0 ;;
  "api repos/"*) git -C "$BARE" rev-parse main 2>/dev/null || exit 1 ;;
  *) echo "unexpected gh $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/"*
export GH="$WORK/bin/gh" GITLEAKS="$WORK/bin/gitleaks" BARE="$WORK/remote.git"
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t; git config --global user.email t@localhost
git config --global init.defaultBranch main
git config --global url."file://$BARE".insteadOf https://github.com/testowner/app-ko-patch.git
pub() { "$ROOT/publish.sh" "$1" app-ko-patch "msg" >"$WORK/out" 2>&1; }
newrepo() { rm -rf "$WORK/$1"; mkdir -p "$WORK/$1"; echo x > "$WORK/$1/f"; }

# 3a. a failed push is retried on the next run instead of exiting "no change"
newrepo a; rm -rf "$BARE"
pub "$WORK/a"; [ $? -ne 0 ] && ok "publish: push to missing remote fails" || ko "publish: push to missing remote fails"
git init -q --bare "$BARE"
pub "$WORK/a"; rc=$?
if [ $rc -eq 0 ] && grep -q "remote verified" "$WORK/out" && [ "$(git -C "$BARE" rev-parse main 2>/dev/null)" = "$(git -C "$WORK/a" rev-parse HEAD)" ]; then
  ok "publish: retry pushes the unpublished commit"; else ko "publish: retry pushes the unpublished commit ($(cat "$WORK/out"))"; fi

# 3b. an existing origin pointing at another repository is refused before pushing
rm -rf "$BARE"; git init -q --bare "$BARE"
git init -q --bare "$WORK/other.git"
git config --global url."file://$WORK/other.git".insteadOf https://github.com/someone/else.git
newrepo b; git -C "$WORK/b" init -q -b main; git -C "$WORK/b" remote add origin https://github.com/someone/else.git
pub "$WORK/b"; rc=$?
if [ $rc -ne 0 ] && ! git -C "$WORK/other.git" rev-parse -q --verify main >/dev/null; then
  ok "publish: refuses foreign origin"; else ko "publish: refuses foreign origin ($(cat "$WORK/out"))"; fi

# 3b2. an extra push URL to another repository is refused too
newrepo b2; git -C "$WORK/b2" init -q -b main; git -C "$WORK/b2" remote add origin https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b2" remote set-url --add --push origin https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b2" remote set-url --add --push origin https://github.com/someone/else.git
pub "$WORK/b2"; rc=$?
if [ $rc -ne 0 ] && ! git -C "$WORK/other.git" rev-parse -q --verify main >/dev/null && ! git -C "$BARE" rev-parse -q --verify main >/dev/null; then
  ok "publish: refuses extra foreign push URL"; else ko "publish: refuses extra foreign push URL ($(cat "$WORK/out"))"; fi

# 3c. publishing from a branch other than main is refused before pushing (even when a main exists)
newrepo c; git -C "$WORK/c" init -q -b main; git -C "$WORK/c" commit -q --allow-empty -m base
git -C "$WORK/c" checkout -q -b feature
pub "$WORK/c"; rc=$?
if [ $rc -ne 0 ] && ! git -C "$BARE" rev-parse -q --verify main >/dev/null && ! git -C "$BARE" rev-parse -q --verify feature >/dev/null; then
  ok "publish: refuses non-main branch"; else ko "publish: refuses non-main branch ($(cat "$WORK/out"))"; fi

# 3d. matching origin (ssh form) is accepted
newrepo d; git -C "$WORK/d" init -q -b main; git -C "$WORK/d" remote add origin git@github.com:testowner/app-ko-patch.git
git config --global url."file://$BARE".insteadOf git@github.com:testowner/app-ko-patch.git
pub "$WORK/d"; rc=$?
[ $rc -eq 0 ] && grep -q "remote verified" "$WORK/out" && ok "publish: accepts matching ssh origin" || ko "publish: accepts matching ssh origin ($(cat "$WORK/out"))"

exit $fail
