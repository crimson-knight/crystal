# shellcheck shell=bash
# shellcheck disable=SC2034 # the scripts that source this file read these
#
# The separation point between crystal-alpha and upstream Crystal, in one
# place. SEPARATION.md records the same commits for readers;
# scripts/test/check_no_upstream_merge_test.sh checks that the two agree.
#
# Sourced by scripts/upstream_reference_report.sh and by the no-upstream-merge
# job in .github/workflows/fork-ci.yml (for the upstream URL).

# The upstream repository, read as a reference only.
UPSTREAM_REPOSITORY_URL="https://github.com/crystal-lang/crystal.git"

# The newest commit of upstream `master` in crystal-alpha's history: the merge
# base of incremental-compilation and crystal-lang/crystal master (tag 1.22.2).
# Every upstream change after it reaches crystal-alpha only as a new commit of
# ours, after a decision record under doc/upstream-decisions/.
UPSTREAM_SEPARATION_POINT="1447d239ffd7b0456fcc183731c5e684b6b074f7"
