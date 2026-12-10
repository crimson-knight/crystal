# crystal-alpha and upstream Crystal

crystal-alpha is the Crystal compiler and standard library kept in this
repository, crimson-knight/crystal. On 2026-12-09 it separated fully from
upstream Crystal ([crystal-lang/crystal](https://github.com/crystal-lang/crystal)).
The whole tree is maintained here. Upstream is a reference we read; every
upstream change that enters this tree does so through a filed decision.

## The separation point

| What | Commit | Date |
|---|---|---|
| Upstream tag `1.22.3`, the last upstream release in our history (merged as `76b6f23619d053e4e4fb2ba608772e1ce0ced1c7`) | `3462c0774d5353a76c5f95cf51cea597ba7b8f29` (tag object `127bbd0e4ba41d6f8b80d5b722d953fb190489b4`) | 2026-11-13 |
| Merge base with upstream `master` (upstream tag `1.22.2`) | `1447d239ffd7b0456fcc183731c5e684b6b074f7` | 2026-10-29 |
| Our head at the separation (`incremental-compilation`) | `2254fe864f93f5ef7c5a15ca3db0d4042947f42d` | 2026-12-08 |

- **Date of separation:** 2026-12-09.
- **The merge base is the point the reference report uses.** Every upstream
  `master` commit after `1447d239ffd7b0456fcc183731c5e684b6b074f7` is
  upstream's work alone. [`scripts/upstream_separation.sh`](scripts/upstream_separation.sh)
  holds that commit for the scripts below.

## What stays compatible

A program that compiles and runs on Crystal 1.22.x compiles and runs the same
on crystal-alpha.

- **Proof:** the [crimson-knight/crystal-conformance](https://github.com/crimson-knight/crystal-conformance)
  suite runs Crystal 1.22.x programs on both compilers and compares the
  results.
- **Scope:** the language, the standard library API, and the behavior of
  programs built with them.

## Direction: AI-first

crystal-alpha grows toward a stricter, AI-first compiled language.

- **Stricter checks** such as `crystal tool strict` give one clear way to write
  each thing, so code written by an AI agent is checked early and read easily.
- **Plain Crystal applications stay compatible.** The conformance suite holds
  that line for programs written against Crystal 1.22.x while the language
  grows stricter.
- **Merging back with upstream one day stays possible.** We keep that option
  open.
- **Stability comes first.** Performance work follows a stable baseline.

## How an upstream change is considered

Nothing arrives from upstream on its own. Each upstream change we consider
gets a decision record.

1. **File a record** under [`doc/upstream-decisions/`](doc/upstream-decisions/):
   one Markdown file per upstream pull request, named with its number (for
   example `17997-http-request-hostname-byte-offset.md`), or per upstream
   commit without a pull request (`commit-<first 12 characters of the id>-<topic>.md`).
2. **State the decision**, adopt or decline, with the reason and what it means
   for compatibility. [`doc/upstream-decisions/README.md`](doc/upstream-decisions/README.md)
   gives the format.
3. **Port an adopted change as a new commit of ours** on its own branch, with
   the record linked from the pull request. The port can adapt the change to
   our tree.

The pull request check `no-upstream-merge` in
[`.github/workflows/fork-ci.yml`](.github/workflows/fork-ci.yml) fetches
every upstream branch and tag. It fails a pull request that adds any commit
reachable from one of them, whether the merge came from upstream `master`, a
release branch or a release tag. A ported change has a new commit id and
passes.

The check sees commit ids only. A squashed or rebased upstream change is a new
commit to it, the same as a port, so it passes the check. So does an upstream
change that is not merged yet: its commits exist only on an upstream pull
request or a contributor's fork, which the check does not fetch. The guard for
these cases is review: every pull request that brings an upstream change links
its decision record, and the reviewer checks the change against it.

[`scripts/upstream_reference_report.sh`](scripts/upstream_reference_report.sh)
lists upstream's `master` commits since the separation point next to the
decision recorded for each.

## License and attribution

crystal-alpha is derived from Crystal, created by Manas Technology Solutions
and the Crystal contributors, and is distributed under the same terms.

- [LICENSE](LICENSE) (Apache License 2.0) and [NOTICE.md](NOTICE.md) are kept
  as upstream wrote them.
- The copyright notices in the source files stay in place.
- crystal-alpha is maintained separately; the Crystal authors do not maintain
  or endorse it.
