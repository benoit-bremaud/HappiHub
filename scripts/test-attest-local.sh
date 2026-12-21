#!/bin/sh
# HappiHub-local cases for scripts/attest.sh, kept out of test-attest.sh so that file stays
# byte-identical to ~/.claude/scripts (#411): the write-with-commit refusals the `gate` recipe relies
# on (an empty capture, an unknown commit, a HEAD moved since the checks) and a tampered note
# signature. Same fake `gh`, bare remote and throwaway SSH key as test-attest.sh. Needs git, ssh-keygen.
set -e
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)
GIT_CONFIG_NOSYSTEM=1
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
GIT_CONFIG_GLOBAL="$work/gitconfig"
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
gh_url=https://github.com/o/r.git
git config --global "url.$work/remote.git.insteadOf" "$gh_url"
n=0
fail() { echo "FAIL $1"; exit 1; }

mkdir -p "$work/bin" "$work/status"
cat > "$work/bin/gh" <<'EOF'
#!/bin/sh
case "$*" in
  "repo view"*) echo o/r ;;
  "api --silent -X POST repos/o/r/statuses/"*) sha=${5##*/}; echo success > "$FAKE_STATUS/$sha" ;;
  "api repos/o/r/commits/"*) sha=${2#repos/o/r/commits/}; sha=${sha%/status}; cat "$FAKE_STATUS/$sha" 2>/dev/null || echo missing ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"
PATH="$work/bin:$PATH" FAKE_STATUS="$work/status"
export PATH FAKE_STATUS

ssh-keygen -q -t ed25519 -N '' -C t@example.com -f "$work/key"
git init -q --bare -b main "$work/remote.git"
git init -q -b main "$work/repo" && cd "$work/repo"
git config user.email t@example.com && git config user.name t
git config gpg.format ssh && git config user.signingkey "$work/key.pub"
git remote add origin "$gh_url"
mkdir -p scripts .github
cp "$root/scripts/attest.sh" scripts/
printf 't@example.com %s\n' "$(cat "$work/key.pub")" > .github/allowed_signers
git add -A && git commit -qm init && git push -q origin main
first=$(git rev-parse HEAD)

# run <expected-exit> <label> <text the output must hold> <command…>
run() {
  want=$1 label=$2 text=$3; shift 3
  rc=0; "$@" > "$work/out" 2>&1 || rc=$?
  [ "$rc" -eq "$want" ] || { cat "$work/out"; fail "$label: exit $rc, expected $want"; }
  grep -qF -- "$text" "$work/out" || { cat "$work/out"; fail "$label: output lacks '$text'"; }
  n=$((n + 1))
}

# The gate passes the SHA it captured before its first check (justfile `gate`): an empty capture, an
# unknown commit and a HEAD moved since the checks are refused.
run 1 "empty captured head refused" "empty commit argument" sh scripts/attest.sh write gate ""
run 1 "unknown commit refused" "unknown commit" sh scripts/attest.sh write gate deadbeef
git commit -q --allow-empty -m moved && git push -q origin main
run 1 "HEAD moved since the checks" "but the checks ran on $first" sh scripts/attest.sh write gate "$first"
git reset -q --hard "$first" && git push -q -f origin main

# A trusted key signed another payload: the principal is found, the signature does not verify.
run 0 "gate written" "gate recorded on $first" sh scripts/attest.sh write gate "$first"
printf 'gate o/r 0000000000000000000000000000000000000000\n' > "$work/payload2"
ssh-keygen -q -Y sign -n local-ci -f "$work/key" "$work/payload2" > /dev/null 2>&1
{ printf 'gate o/r %s\n' "$first"; cat "$work/payload2.sig"; } | git notes --ref refs/notes/gate add -f -F - "$first" 2> /dev/null
git push -q -f origin refs/notes/gate
run 1 "trusted signature over another payload refused" "bad signature" sh scripts/attest.sh verify gate HEAD

echo "test-attest-local: $n cases passed"
