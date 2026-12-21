#!/bin/sh
# Tests for scripts/attest.sh (#213, ADR-0003/0004) and scripts/check-cassettes.sh, against a fake
# `gh` (commit statuses kept in files), a bare remote and throwaway SSH keys: the attestation is
# written and pushed, verified from a second clone, and refused when missing, forged, moved to
# another commit or carried by a non-release or unsigned tag. A Forgejo origin (#565) runs against
# a fake `curl`. The origins carry forge-shaped URLs, rewritten to local bare repositories by
# url.<path>.insteadOf. Needs git, ssh-keygen, jq, gitleaks.
set -e
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)
# Ignore the user's global and system git config (tag.gpgSign, hooks, signing), #511.
GIT_CONFIG_NOSYSTEM=1
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
GIT_CONFIG_GLOBAL="$work/gitconfig"
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
gh_url=https://github.com/o/r.git fj_url=git@git.bb-homelab.local:benoit/cub.git
git config --global "url.$work/remote.git.insteadOf" "$gh_url"
git config --global "url.$work/forge.git.insteadOf" "$fj_url"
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
# Fake Forgejo API: refuses a call without the token header, keeps statuses in files (fj-<sha>).
cat > "$work/bin/curl" <<'EOF'
#!/bin/sh
[ "$1" = -q ] || { echo "curl: -q must come first (a curlrc would be read)" >&2; exit 2; }
auth='' data=''
while [ $# -gt 1 ]; do
  case "$1" in
    -H) case "$2" in @*) auth=${2#@} ;; esac; shift ;;
    -d) data=$2; shift ;;
    -m | -o) shift ;;
  esac
  shift
done
url=$1 api=https://git.bb-homelab.local/api/v1/repos
grep -qx 'Authorization: token sekret-token' "$auth" 2> /dev/null || { echo "curl: (22) 401" >&2; exit 22; }
[ -z "${FAKE_CURL_FAIL:-}" ] || { echo "curl: (22) 500" >&2; exit 22; }
case "$url" in
  "$api/benoit/cub" | "$api/Benoit/Cub") echo '{"full_name":"benoit/cub"}' ;;
  "$api/benoit/cub/statuses/"*)
    case "$data" in *'"state":"success"'*'"context":"gate"'*) echo success > "$FAKE_STATUS/fj-${url##*/}" ;; *) exit 22 ;; esac ;;
  "$api/benoit/cub/commits/"*"/status?page="*) # the gate on page FAKE_GATE_PAGE (default 1)
    sha=${url%%/status*}; sha=${sha##*/} page=${url##*page=}; page=${page%%&*}
    if [ "$page" -lt "${FAKE_GATE_PAGE:-1}" ]; then echo '{"statuses":[{"context":"ci","status":"success"}]}'
    elif [ "$page" -gt "${FAKE_GATE_PAGE:-1}" ]; then echo '{"total_count":0,"statuses":null}'
    elif [ -e "$FAKE_STATUS/fj-$sha" ]; then echo '{"statuses":[{"context":"ci","status":"failure"},{"context":"gate","status":"success"}]}'
    else echo '{"statuses":[{"context":"ci","status":"success"}]}'; fi ;;
  *) echo "curl: (22) 404 $url" >&2; exit 22 ;;
esac
EOF
chmod +x "$work/bin/gh" "$work/bin/curl"
PATH="$work/bin:$PATH" FAKE_STATUS="$work/status" FORGEJO_TOKEN_FILE="$work/token"
export PATH FAKE_STATUS FORGEJO_TOKEN_FILE
printf 'sekret-token\n' > "$work/token"

ssh-keygen -q -t ed25519 -N '' -C t@example.com -f "$work/key"
ssh-keygen -q -t ed25519 -N '' -C x@example.com -f "$work/other"
git init -q --bare -b main "$work/remote.git"
repo="$work/repo"
git init -q -b main "$repo" && cd "$repo"
git config user.email t@example.com && git config user.name t
git config gpg.format ssh && git config user.signingkey "$work/key.pub"
git config tag.gpgSign true # the unsigned case must hold even when signing is the default (#511)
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

run 1 "no status, no gate" "status gate is missing" sh scripts/attest.sh verify gate HEAD
run 0 "gate written" "gate recorded on $first" sh scripts/attest.sh write gate "$first"
git ls-remote --exit-code origin refs/notes/gate > /dev/null || fail "gate note not pushed"; n=$((n + 1))
run 0 "gate verified" "gate verified on $first (t@example.com)" sh scripts/attest.sh verify gate HEAD
run 1 "no staging note yet" "no deploy/staging note" sh scripts/attest.sh verify deploy/staging HEAD
run 1 "unknown kind" "unknown kind" sh scripts/attest.sh write prod

# A second clone fetches the notes before reading and before adding (no forked notes history).
git clone -q "$gh_url" "$work/clone"
cd "$work/clone"
git config user.email t@example.com && git config user.name t
git config gpg.format ssh && git config user.signingkey "$work/key.pub"
run 0 "gate verified from a clone" "gate verified on $first" sh scripts/attest.sh verify gate HEAD
run 0 "staging attested from the clone" "deploy/staging recorded" sh scripts/attest.sh write deploy/staging
cd "$repo"
run 0 "staging note fetched back" "deploy/staging verified on $first" sh scripts/attest.sh verify deploy/staging HEAD

# Concurrent push (#372): a pre-push hook makes the clone push its gate note between our fetch and
# our push, once; write refetches, re-adds its note on top and retries, keeping the clone's note.
cd "$work/clone" && git commit -q --allow-empty -m other && git push -q origin main
other=$(git rev-parse HEAD)
cd "$repo" && git pull -q origin main && git commit -q --allow-empty -m mine && git push -q origin main
mine=$(git rev-parse HEAD)
cat > .git/hooks/pre-push <<EOF
#!/bin/sh
grep -q refs/notes/gate || exit 0
[ -e "$work/raced" ] && exit 0
touch "$work/raced"
unset \$(git rev-parse --local-env-vars)
cd "$work/clone" && sh scripts/attest.sh write gate "$other" > /dev/null
EOF
chmod +x .git/hooks/pre-push
run 0 "gate written after a concurrent push" "retrying" sh scripts/attest.sh write gate "$mine"
rm .git/hooks/pre-push
[ -e "$work/raced" ] || fail "the concurrent push did not happen"; n=$((n + 1))
run 0 "own note kept" "gate verified on $mine" sh scripts/attest.sh verify gate "$mine"
run 0 "concurrent note kept" "gate verified on $other" sh scripts/attest.sh verify gate "$other"
printf '#!/bin/sh\necho refused by hook >&2\nexit 1\n' > .git/hooks/pre-push && chmod +x .git/hooks/pre-push
run 1 "other push failure not retried" "could not record the gate note" sh scripts/attest.sh write gate "$mine"
grep -q retrying "$work/out" && fail "a refused push was retried"; n=$((n + 1))
rm .git/hooks/pre-push

# write refuses what the gate did not see: a dirty tree, an unpushed HEAD.
echo b > b
run 1 "dirty tree refused" "uncommitted changes" sh scripts/attest.sh write gate
git add b && git commit -qm second
run 1 "unpushed HEAD refused" "is not pushed" sh scripts/attest.sh write gate
git push -q origin main
second=$(git rev-parse HEAD)

# Forgeries: a note signed by a key outside the trust store (even one the checkout trusts), a
# note copied to another commit.
echo success > "$work/status/$second"
printf 'gate o/r %s\n' "$second" > "$work/payload"
ssh-keygen -q -Y sign -n local-ci -f "$work/other" "$work/payload" > /dev/null 2>&1
cat "$work/payload" "$work/payload.sig" | git notes --ref refs/notes/gate add -f -F - "$second"
git push -q origin refs/notes/gate
run 1 "foreign key refused" "not signed by a key" sh scripts/attest.sh verify gate HEAD
printf 'x@example.com %s\n' "$(cat "$work/other.pub")" >> .github/allowed_signers
run 1 "trust store of the checkout ignored" "not signed by a key" sh scripts/attest.sh verify gate HEAD
git checkout -q .github/allowed_signers
# The overwrite is intended (its "Overwriting existing notes" line is noise); copy fails if $first has no note.
git notes --ref refs/notes/gate copy -f "$first" "$second" 2> /dev/null || fail "note not copied to $second"
git push -q origin refs/notes/gate
run 1 "note moved to another commit refused" "names another commit" sh scripts/attest.sh verify gate HEAD

# Release checks: a signed stable tag on the attested commit passes, anything else is refused.
git tag -s -m v1.0.0 v1.0.0 "$first"
run 0 "signed stable tag" "$first" sh scripts/attest.sh release v1.0.0
git tag -s -m rc v1.1.0-rc.1 "$first"
run 1 "pre-release refused" "not a stable release tag" sh scripts/attest.sh release v1.1.0-rc.1
git tag -a --no-sign -m unsigned v1.2.0 "$first"
run 1 "unsigned tag refused" "is not signed" sh scripts/attest.sh release v1.2.0
git tag -s -m v2.0.0 v2.0.0 "$second"
run 1 "tag on a commit with a moved note refused" "names another commit" sh scripts/attest.sh release v2.0.0
echo c > c && git add c && git commit -qm third && git push -q origin main
run 0 "third commit gated" "gate recorded" sh scripts/attest.sh write gate
git tag -s -m v3.0.0 v3.0.0 HEAD
run 1 "tag without the staging QA note refused" "no deploy/staging note" sh scripts/attest.sh release v3.0.0

# Forgejo origin (#565): same note, the commit status through the Forgejo API with the token file.
git init -q --bare -b main "$work/forge.git"
git init -q -b main "$work/cub" && cd "$work/cub"
git config user.email t@example.com && git config user.name t
git config gpg.format ssh && git config user.signingkey "$work/key.pub"
git remote add origin "$fj_url"
git remote add github "$gh_url" # a second remote is never used to resolve the repository
mkdir -p scripts .github
cp "$root/scripts/attest.sh" scripts/
printf 't@example.com %s\n' "$(cat "$work/key.pub")" > .github/allowed_signers
git add -A && git commit -qm init && git push -q origin main
cub=$(git rev-parse HEAD)
run 0 "forgejo origin resolved" "forgejo benoit/cub" sh scripts/attest.sh origin
run 1 "forgejo: no status, no gate" "status gate is missing" sh scripts/attest.sh verify gate HEAD
run 0 "forgejo: gate written" "gate recorded on $cub" sh scripts/attest.sh write gate "$cub"
[ -e "$work/status/fj-$cub" ] || fail "forgejo status not written"; n=$((n + 1))
[ ! -e "$work/status/$cub" ] || fail "the status went to GitHub"; n=$((n + 1))
git notes --ref refs/notes/gate show "$cub" | head -n 1 | grep -qx "gate benoit/cub $cub" || fail "forgejo note payload"; n=$((n + 1))
run 0 "forgejo: gate verified" "gate verified on $cub (t@example.com)" sh scripts/attest.sh verify gate HEAD
FAKE_GATE_PAGE=3 run 0 "forgejo: gate status on a later page" "gate verified on $cub" sh scripts/attest.sh verify gate HEAD
FAKE_GATE_PAGE=99 run 1 "forgejo: endless status pages fail" "more than 1000 commit statuses" sh scripts/attest.sh verify gate HEAD
FAKE_CURL_FAIL=1 run 1 "forgejo: API error is not a pass" "could not resolve the Forgejo repository" sh scripts/attest.sh verify gate HEAD
FORGEJO_TOKEN_FILE="$work/absent" run 1 "forgejo: no token file" "no readable Forgejo token file" sh scripts/attest.sh verify gate HEAD
printf 'wrong\n' > "$work/badtoken"
FORGEJO_TOKEN_FILE="$work/badtoken" run 1 "forgejo: refused token" "could not resolve the Forgejo repository" sh scripts/attest.sh verify gate HEAD
sh scripts/attest.sh verify gate HEAD 2>&1 | grep -q sekret-token && fail "the token was printed"; n=$((n + 1))
rm "$work/status/fj-$cub" && run 1 "forgejo: note without its status" "status gate is missing" sh scripts/attest.sh verify gate HEAD
# URL spellings of the two allowed hosts, and everything else refused.
for u in ssh://git@git.bb-homelab.local:2222/benoit/cub.git https://git.bb-homelab.local/Benoit/Cub ssh://git@git.bb-homelab.local/benoit/cub.git/; do
  git config remote.origin.url "$u"
  run 0 "forgejo url $u" "forgejo benoit/cub" sh scripts/attest.sh origin
done
for u in git@github.com:o/r.git ssh://git@github.com/o/r https://github.com/o/r.git; do
  git config remote.origin.url "$u"
  run 0 "github url $u" "github o/r" sh scripts/attest.sh origin
done
for u in https://gitlab.com/o/r.git "$work/remote.git" https://github.com.evil.example/o/r.git git@git.bb-homelab.local.evil.example:o/r.git \
  https://git.bb-homelab.local/benoit https://github.com/o/r/extra 'https://github.com/o/r;x.git' http://github.com/o/r.git; do
  git config remote.origin.url "$u"
  run 1 "origin $u refused" "attest: origin (" sh scripts/attest.sh origin
done
fake_login=bob:s3cr3tpw # a made-up login, joined below so no scanner reads a URL with a password here
git config remote.origin.url "https://$fake_login@gitlab.com/o/r.git"
run 1 "credentials of a refused origin are masked" "origin (https://***@gitlab.com/o/r.git)" sh scripts/attest.sh origin
grep -q s3cr3tpw "$work/out" && fail "a refused origin printed its credentials"
git config remote.origin.url git@git.bb-homelab.local:-o/r.git
run 1 "owner starting with a dash refused" "does not name an owner/repo" sh scripts/attest.sh origin
git config remote.origin.url "$fj_url"
git remote remove origin
run 1 "no origin refused" "no origin remote" sh scripts/attest.sh origin
cd "$repo"

# Cassette filter.
c="$work/cassettes"
mkdir -p "$c"
printf '{"request":{"url":"https://api.example.com/x","headers":{"accept":"json"}},"user":"a@example.com","bot":"b@api.example.com"}\n' > "$c/ok.json"
run 0 "clean cassette" "clean" sh "$root/scripts/check-cassettes.sh" "$c"
printf '{"headers":{"Authorization":"Bearer x"}}\n' > "$c/auth.json"
run 1 "credential header refused" "credential header" sh "$root/scripts/check-cassettes.sh" "$c"
grep -q Bearer "$work/out" && fail "the credential value was printed"; n=$((n + 1))
rm "$c/auth.json"
printf '{"headers":[{"name":"Cookie","value":"sid=x"}]}\n' > "$c/har.json"
run 1 "HAR-style header refused" "credential header" sh "$root/scripts/check-cassettes.sh" "$c"
rm "$c/har.json"
printf '{"user":"jane.doe@gmail.com"}\n' > "$c/pii.json"
run 1 "personal email refused" "email address" sh "$root/scripts/check-cassettes.sh" "$c"

echo "test-attest: $n cases passed"
