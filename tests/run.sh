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

# 3. publish.sh with stubbed gh/gitleaks. Git transport is mocked: a git wrapper (on PATH for publish.sh only)
#    records each push and sends it to a local bare repo, so nothing ever leaves this machine.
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
cat > "$WORK/bin/git" <<'STUB'
#!/bin/sh
if [ "$1" = push ]; then
  echo "push from $PWD" >> "$PUSHLOG"
  exec "$REALGIT" push -q "$BARE" HEAD:main
fi
exec "$REALGIT" "$@"
STUB
chmod +x "$WORK/bin/"*
export GH="$WORK/bin/gh" GITLEAKS="$WORK/bin/gitleaks" BARE="$WORK/remote.git" PUSHLOG="$WORK/pushes" REALGIT=$(command -v git)
export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t; git config --global user.email t@localhost
git config --global init.defaultBranch main
pub() { : > "$PUSHLOG"; PATH="$WORK/bin:$PATH" "$ROOT/publish.sh" "$1" app-ko-patch "msg" >"$WORK/out" 2>&1; }
newrepo() { rm -rf "$WORK/$1"; mkdir -p "$WORK/$1"; echo x > "$WORK/$1/f"; }
refused() {  # $1 = test name; passes when publish failed and nothing was pushed
  if [ $rc -ne 0 ] && [ ! -s "$PUSHLOG" ] && ! git -C "$BARE" rev-parse -q --verify main >/dev/null; then ok "$1"; else ko "$1 ($(cat "$WORK/out"))"; fi; }
fresh() { rm -rf "$BARE"; git init -q --bare "$BARE"; }
withorigin() { newrepo "$1"; git -C "$WORK/$1" init -q -b main; git -C "$WORK/$1" remote add origin "$2"; }

# 3a. a failed push is retried on the next run instead of exiting "no change"
newrepo a; rm -rf "$BARE"
pub "$WORK/a"; [ $? -ne 0 ] && ok "publish: push to missing remote fails" || ko "publish: push to missing remote fails"
git init -q --bare "$BARE"
pub "$WORK/a"; rc=$?
if [ $rc -eq 0 ] && grep -q "remote verified" "$WORK/out" && [ "$(git -C "$BARE" rev-parse main 2>/dev/null)" = "$(git -C "$WORK/a" rev-parse HEAD)" ]; then
  ok "publish: retry pushes the unpublished commit"; else ko "publish: retry pushes the unpublished commit ($(cat "$WORK/out"))"; fi

# 3b. an existing origin pointing at another repository is refused before pushing
fresh; withorigin b https://github.com/someone/else.git
pub "$WORK/b"; rc=$?; refused "publish: refuses foreign origin"

# 3b2. an extra push URL to another repository is refused too
fresh; withorigin b2 https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b2" remote set-url --add --push origin https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b2" remote set-url --add --push origin https://github.com/someone/else.git
pub "$WORK/b2"; rc=$?; refused "publish: refuses extra foreign push URL"

# 3b3. several origin.url values (no pushurl) push to all of them: refused, whatever their order
fresh; withorigin b3 https://github.com/someone/else.git
git -C "$WORK/b3" config --add remote.origin.url https://github.com/testowner/app-ko-patch.git
pub "$WORK/b3"; rc=$?; refused "publish: refuses several origin URLs"

# 3b4. several push URLs are refused even when each is the expected repository
fresh; withorigin b4 https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b4" remote set-url --add --push origin https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b4" remote set-url --add --push origin git@github.com:testowner/app-ko-patch.git
pub "$WORK/b4"; rc=$?; refused "publish: refuses several push URLs"

# 3b5. an insteadOf rewrite that sends the expected URL elsewhere is refused
fresh; withorigin b5 https://github.com/testowner/app-ko-patch.git
git -C "$WORK/b5" config url.https://github.com/someone/else.git.pushInsteadOf https://github.com/testowner/app-ko-patch.git
pub "$WORK/b5"; rc=$?; refused "publish: refuses rewritten push destination"

# 3b6. a refusal never prints credentials embedded in the origin URL
fresh; withorigin b6 https://x-access-token:FAKESECRET123@github.com/someone/else.git
pub "$WORK/b6"; rc=$?; refused "publish: refuses credentialed foreign origin"
grep -q FAKESECRET123 "$WORK/out" && ko "publish: refusal does not print credentials" || ok "publish: refusal does not print credentials"

# 3c. publishing from a branch other than main is refused before pushing (even when a main exists)
fresh; newrepo c; git -C "$WORK/c" init -q -b main; git -C "$WORK/c" commit -q --allow-empty -m base
git -C "$WORK/c" checkout -q -b feature
pub "$WORK/c"; rc=$?; refused "publish: refuses non-main branch"

# 3d. matching origin (ssh form) is accepted
fresh; withorigin d git@github.com:testowner/app-ko-patch.git
pub "$WORK/d"; rc=$?
[ $rc -eq 0 ] && grep -q "remote verified" "$WORK/out" && ok "publish: accepts matching ssh origin" || ko "publish: accepts matching ssh origin ($(cat "$WORK/out"))"

exit $fail
