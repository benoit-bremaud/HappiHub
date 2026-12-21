#!/bin/sh
# Tests for scripts/merge-body.sh (#433).
set -eu
here=$(dirname "$0")
fail=0
check() { # name, input, expected
	got=$(printf '%s' "$2" | sh "$here/merge-body.sh")
	if [ "$got" = "$3" ]; then :; else
		echo "FAIL $1: got [$got] want [$3]"
		fail=1
	fi
}
check trailer 'Fix it.
Co-authored-by: Claude <noreply@anthropic.com>' 'Fix it.'
check indented-trailer 'Fix it.
  co-authored-by: x <y@z>' 'Fix it.'
check marker 'Closes #1

🤖 Generated with [Claude Code](https://claude.com/claude-code)' 'Closes #1'
check prose-kept 'The index is generated with build_domain_notes.py' 'The index is generated with build_domain_notes.py'
check empty '' ''
checked() { # name, input, expected exit status of --check
	rc=0
	printf '%s\n' "$2" | sh "$here/merge-body.sh" --check || rc=$?
	if [ "$rc" = "$3" ]; then :; else
		echo "FAIL check-$1: got $rc want $3"
		fail=1
	fi
}
checked github-tail 'Fix it.

---------

Co-authored-by: Claude <noreply@anthropic.com>' 0
checked lowercase-indented 'Fix it.
  co-authored-by: x <y@z>' 0
checked prose 'appends the branch commits'"'"' Co-authored-by trailers' 1
checked empty '' 1
[ "$fail" = 0 ] && echo "test-merge-body: 9 cases passed"
exit "$fail"
