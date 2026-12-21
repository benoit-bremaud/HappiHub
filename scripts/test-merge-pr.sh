#!/bin/sh
# Tests for scripts/merge-pr.sh (#565) against a fake `gh`, a fake `curl` (Forgejo API) and a stub
# attest.sh (its own tests: test-attest.sh): on both forges the merge is asked only for the exact
# head commit the attestation was verified on, with the filtered body, and is reported failed when
# the attestation is missing, the pull request is not open, the forge refuses (head moved) or the
# squash commit carries a co-author trailer. Needs git, jq.
set -e
# shellcheck disable=SC2046 # one variable name per word
unset $(git rev-parse --local-env-vars)
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
n=0
fail() { echo "FAIL $1"; exit 1; }

# A repository whose origin (a local bare one) holds the pull request head.
git init -q --bare -b main "$work/remote.git"
git init -q -b main "$work/repo" && cd "$work/repo"
git config user.email t@example.com && git config user.name t
git remote add origin "$work/remote.git"
git commit -q --allow-empty -m init && git push -q origin main
sha=$(git rev-parse HEAD)
mkdir scripts
cp "$root/scripts/merge-pr.sh" "$root/scripts/merge-body.sh" scripts/
# Stub attest.sh: the forge under test, and an attestation that holds unless FAKE_VERIFY is set.
cat > scripts/attest.sh <<'EOF'
#!/bin/sh
echo "attest $*" >> "$FAKE_LOG"
case "$1" in
  origin) echo "$FAKE_ORIGIN" ;;
  verify) [ -z "$FAKE_VERIFY" ] || { echo "attest: status gate is missing on $3" >&2; exit 1; } ;;
esac
EOF

mkdir "$work/bin"
cat > "$work/bin/gh" <<'EOF'
#!/bin/sh
echo "gh $*" >> "$FAKE_LOG"
case "$*" in
  "pr view 7 --repo o/r --json headRefOid"*) echo "$FAKE_HEAD" ;;
  "pr view 7 --repo o/r --json body"*) printf '%s\n' "$FAKE_BODY" ;;
  "pr merge 7 --repo o/r --squash --match-head-commit "*) [ -z "$FAKE_REFUSE" ] || exit 1; while [ $# -gt 1 ]; do shift; done; printf '%s' "$1" > "$FAKE_SENT" ;;
  "pr view 7 --repo o/r --json mergeCommit"*) echo abc123 ;;
  "api repos/o/r/commits/abc123"*) printf '%s\n' "$FAKE_SQUASH" ;;
  *) exit 1 ;;
esac
EOF
cat > "$work/bin/curl" <<'EOF'
#!/bin/sh
[ "$1" = -q ] || { echo "curl: -q must come first (a curlrc would be read)" >&2; exit 2; }
auth='' data=''
while [ $# -gt 1 ]; do
  case "$1" in
    -H) case "$2" in @*) auth=${2#@} ;; esac; shift ;;
    -d) data=${2#@}; shift ;;
    -m | -o) shift ;;
  esac
  shift
done
url=$1 api=https://git.bb-homelab.local/api/v1/repos/benoit/cub
echo "curl ${url#"$api"}" >> "$FAKE_LOG"
grep -qx 'Authorization: token sekret-token' "$auth" 2> /dev/null || { echo "curl: (22) 401" >&2; exit 22; }
case "$url" in
  "$api/pulls/7")
    if [ -e "$FAKE_SENT" ]; then state=closed merged=true; else state=${FAKE_STATE:-open} merged=false; fi
    jq -n --arg sha "$FAKE_HEAD" --arg body "$FAKE_BODY" --arg state "$state" --argjson merged "$merged" \
      '{state: $state, merged: $merged, title: "feat: thing", body: $body, head: {sha: $sha}, merge_commit_sha: (if $merged then "abc123" else null end)}' ;;
  "$api/pulls/7/merge") [ -z "$FAKE_REFUSE" ] || { echo "curl: (22) 409" >&2; exit 22; }; cp "$data" "$FAKE_SENT" ;;
  "$api/git/commits/abc123") jq -n --arg m "$FAKE_SQUASH" '{commit: {message: $m}}' ;;
  *) echo "curl: (22) 404" >&2; exit 22 ;;
esac
EOF
chmod +x "$work/bin/gh" "$work/bin/curl"
printf 'sekret-token\n' > "$work/token"
PATH="$work/bin:$PATH" FAKE_LOG="$work/log" FAKE_SENT="$work/sent" FORGEJO_TOKEN_FILE="$work/token"
FAKE_ORIGIN='' FAKE_VERIFY='' FAKE_HEAD=$sha FAKE_STATE='' FAKE_REFUSE='' FAKE_SQUASH='feat: thing (#7)'
FAKE_BODY='Do the thing.

Closes #1
Co-authored-by: x <y@z>'
export PATH FAKE_LOG FAKE_SENT FORGEJO_TOKEN_FILE FAKE_ORIGIN FAKE_VERIFY FAKE_HEAD FAKE_STATE FAKE_REFUSE FAKE_SQUASH FAKE_BODY

# run <expected-exit> <label> <text the output must hold> [merge-pr.sh arguments, default 7]
run() {
  want=$1 label=$2 text=$3; shift 3
  [ $# -gt 0 ] || set -- 7
  : > "$FAKE_LOG"; rm -f "$FAKE_SENT"
  rc=0; sh scripts/merge-pr.sh "$@" > "$work/out" 2>&1 || rc=$?
  [ "$rc" -eq "$want" ] || { cat "$work/out"; fail "$label: exit $rc, expected $want"; }
  [ -z "$text" ] || grep -qF -- "$text" "$work/out" || { cat "$work/out"; fail "$label: output lacks '$text'"; }
  grep -q sekret-token "$work/out" "$FAKE_LOG" && fail "$label: the token was printed"
  n=$((n + 1))
}
unsent() { [ ! -e "$FAKE_SENT" ] || fail "$1: a merge was asked"; n=$((n + 1)); }
verified() { grep -qx "attest verify gate $sha" "$FAKE_LOG" || fail "$1: the attestation of $sha was not verified"; n=$((n + 1)); }
moved=$(printf '%040d' 0)

for forge in "forgejo benoit/cub" "github o/r"; do
  FAKE_ORIGIN=$forge f=${forge%% *}
  run 0 "$f: attested head merged" ""; verified "$f"
  grep -q 'Co-authored-by' "$FAKE_SENT" && fail "$f: the body kept a co-author trailer"
  grep -q 'Closes #1' "$FAKE_SENT" || fail "$f: the body lost its text"
  n=$((n + 2))
  FAKE_VERIFY=1 run 1 "$f: no attestation, no merge" "status gate is missing"; unsent "$f unattested"
  FAKE_HEAD=$moved run 1 "$f: unknown head, no merge" "could not fetch the head commit"; unsent "$f unknown head"
  FAKE_HEAD='' run 1 "$f: no head, no merge" "has no head commit"; unsent "$f no head"
  FAKE_REFUSE=1 run 1 "$f: forge refusal reported" ""; verified "$f refusal"
  FAKE_SQUASH='feat: thing (#7)

Co-authored-by: x <y@z>' run 1 "$f: trailer on the squash commit" "still carries a Co-authored-by trailer"
  FAKE_SQUASH='' run 1 "$f: unreadable squash commit" "no readable message"
done

# Forgejo only: the request pins the verified head, and a pull request that is not open is refused.
FAKE_ORIGIN="forgejo benoit/cub"
run 0 "forgejo: merge request" "squash-merged as abc123"
jq -e --arg sha "$sha" '.Do == "squash" and .head_commit_id == $sha and .MergeTitleField == "feat: thing (#7)" and (keys | length) == 4' \
  "$FAKE_SENT" > /dev/null || fail "forgejo: wrong merge request"; n=$((n + 1))
FAKE_REFUSE=1 run 1 "forgejo: moved head message" "head moved"
FAKE_REFUSE=1 run 1 "forgejo: a failed merge call claims no state" "its state is unknown, read the pull request before retrying"
FAKE_STATE=closed run 1 "forgejo: closed pull request" "is not open"; unsent "forgejo closed"
grep -q 'attest verify' "$FAKE_LOG" && fail "forgejo: a closed pull request reached the attestation"; n=$((n + 1))
FORGEJO_TOKEN_FILE="$work/absent" run 1 "forgejo: no token file" "no readable Forgejo token file"; unsent "forgejo no token"
# GitHub only: the merge pins the verified head.
FAKE_ORIGIN="github o/r"
run 0 "github: merge request" ""
grep -q "^gh pr merge 7 --repo o/r --squash --match-head-commit $sha --body " "$FAKE_LOG" || fail "github: the merge does not pin $sha"; n=$((n + 1))

# Arguments and origin.
for a in '' 7x '7;id' -7 '7 8'; do run 1 "argument '$a' refused" "by its number" "$a"; done
run 1 "two arguments refused" "usage" 7 8
FAKE_ORIGIN="gitea o/r" run 1 "unknown forge refused" "unknown forge"; unsent "unknown forge"
cat > scripts/attest.sh <<'EOF'
#!/bin/sh
echo "attest: origin (x) is neither github.com nor git.bb-homelab.local" >&2; exit 1
EOF
run 1 "unsupported origin refused" "is neither"; unsent "unsupported origin"

echo "test-merge-pr: $n cases passed"
