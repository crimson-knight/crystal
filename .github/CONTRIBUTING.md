# Contributing to crystal-alpha

Thank you for helping. crystal-alpha is the Crystal compiler and standard library kept in this repository; work targets the `incremental-compilation` branch. A change that would bring in upstream Crystal code goes through a decision record first ([SEPARATION.md](../SEPARATION.md)). Everyone, person or agent, follows the same steps below. Follow the [Code of Conduct](../CODE_OF_CONDUCT.md).

We follow [Amber’s contributor process](https://github.com/amberframework/amber/blob/v2-dev/.github/CONTRIBUTING.md). The shared workflow is coming. Until it arrives, contributors and maintainers coordinate on the issue and reviewers check the issue link by hand.

## Before you start

Questions and early ideas go in an issue; open a change issue once there is a defect or an agreed change.

1. Every change starts from an issue. If none exists, open one in the shape below and wait for a maintainer to confirm it on the issue before starting work. A typo or a broken link needs no issue: write `No issue: <why>` in the description.
2. Read the issue, every comment on it, and its linked pull requests. Search open pull requests for `#N`: `gh pr list -R crimson-knight/crystal --search "#N"`.
3. If someone has claimed it, or an open pull request already fixes it, pick another issue, or ask on the issue whether they want help.
4. Do steps 2 and 3 again just before you open your pull request. Two people fixing one bug wastes both their time.

## How work is stated

An issue that someone with no history in the project can pick up is short, in this order:

1. **What is wrong:** the symptom a user would recognize, in two or three sentences. A bug adds steps to reproduce, the expected result, the actual result, and the versions.
2. **What we found:** a short list, each line with a file and line.
3. **The open question,** when there is one: in bold, on its own line, then one sentence on why it is the question.
4. **What done looks like:** checks a contributor can run, each a spec name or a command with its expected result. These checks are the test.
5. **One warning** for the trap, and **one note on scope.**

Everything else (links, logs, traces, evidence, decisions already made) goes in a `<details>` block at the end of the body, or in an attached file when it is long. Mark every type, method, file and command as code.

## Coordinating work

Comment on the issue with your plan and wait for a maintainer to confirm who will take it. If you stop, leave a progress note so someone else can pick it up. Ask the current contributor before taking over.

Open a draft pull request when you have a first commit. Under **Issue**, write `Closes #N` for a complete fix or `Part of #N` for a partial one. Replace `N` with the issue number. For a typo or broken link, explain the exception with `No issue:` and a short reason.

## How review works

Every pull request is reviewed by a fresh reviewer who did not write it, whoever wrote the change. The review states the commit it read, a verdict (APPROVED or NEEDS CHANGES) and each finding as MAJOR or MINOR. A re-review judges each MAJOR again against the new commits.

**MAJOR** (the pull request does not merge until it is fixed):

- A failing or missing CI check; CI on the pull request is the proof, and a result that ran only on the author's machine counts as unverified.
- Something listed under "What done looks like" on the issue that the change does not do.
- A claim in the description that the diff contradicts.
- Work that can get stuck with no recovery: a job, fiber or connection that can stop without reaching success or a visible failure.
- This repository applies a stricter rule than Amber’s advisory guidance. A change to a public method, setting or default requires an upgrade note before merge.
- A missing boundary test: for each new or changed behavior, specs for the smallest valid value, the largest valid value and one step outside each, with the specific error asserted.
- A deleted, skipped or loosened spec without a reason and a same-layer replacement.
- An unpinned dependency, or a CI action not pinned to a full commit SHA.
- `shard.yml` holding anything but package facts.

**MINOR** (fix it in this pull request or file an issue for it): wording of doc comments and messages, and style the formatter does not decide.

## Style

- [Crystal coding style](https://crystal-lang.org/reference/latest/conventions/coding_style.html), checked on pull requests by [Fork CI](workflows/fork-ci.yml) with this branch’s formatter. [Lint](workflows/lint.yml) runs nightly and on manual dispatch.
- [Documenting code](https://crystal-lang.org/reference/latest/conventions/documenting_code.html): every public type and method.
- Compiler and standard library specs live in `spec/`, mirroring `src/`; see the [standard library tests](../CONTRIBUTING.md#the-standard-library) and [compiler build and tests](../CONTRIBUTING.md#the-compiler-itself). [UPGRADING.md](../UPGRADING.md) covers migration between releases.

### Build and test this fork

Fork [crimson-knight/crystal](https://github.com/crimson-knight/crystal), clone your fork and start a feature branch from `incremental-compilation`. Use this checkout for the build instructions in the root guide. Its checkout, issue tracker, RFC and core team instructions describe upstream Crystal.

For a fresh checkout with Homebrew’s crystal-alpha and LLVM 21, run this from the repository root. The installed wrapper selects the bottled standard library. Use its compiler binary directly for the first build so it finds this checkout’s LLVM extension and library sources.

```sh
(
set -e
CRYSTAL="$(brew --prefix agent-crystal)/libexec/agent-crystal-bin"
LLVM_CONFIG="$(brew --prefix llvm@21)/bin/llvm-config"
export CRYSTAL LLVM_CONFIG
export CRYSTAL_PATH="./lib:$PWD/src"
test -x "$CRYSTAL"
test -x "$LLVM_CONFIG"
test "$("$CRYSTAL" env CRYSTAL_PATH)" = "$CRYSTAL_PATH"
make CRYSTAL="$CRYSTAL" crystal
test -x .build/crystal
test "$(bin/crystal env CRYSTAL_PATH)" = "$CRYSTAL_PATH"
bin/crystal spec spec/std/string_spec.cr
)
```

The local wrapper reports the compiled compiler in `.build/`. Substitute the spec for your change on the last command line.
