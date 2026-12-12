# Working on crystal-alpha

This repository maintains the Crystal compiler and standard library separately
from upstream. `crystal-alpha build --incremental` fingerprints files and
reuses cached parse results across edits. Strict mode checks overrides and lets
eligible methods share a typed body across callers. Strict and ordinary files
can call each other. Preserve the [Crystal 1.22.x compatibility promise](SEPARATION.md).

## Install with Homebrew

The [agent-crystal tap](https://github.com/crimson-knight/homebrew-agent-crystal)
provides the `crystal-alpha` command. For a fresh install, the following checks
the [1.22.3-incremental-10 formula](https://github.com/crimson-knight/homebrew-agent-crystal/blob/0f9253ae5b38c046ae06eebb09461812cb59d69a/Formula/agent-crystal.rb)
before Homebrew verifies the bottle or source archive against its SHA-256.

```sh
(
  set -e
  brew tap crimson-knight/agent-crystal
  tap=$(brew --repo crimson-knight/agent-crystal)
  printf '%s  %s\n' 7b58ddd511aef048eda2e93803bfb207333389a1317b28af798a4f957c456187 \
    "$tap/Formula/agent-crystal.rb" | shasum -a 256 -c -
  HOMEBREW_NO_AUTO_UPDATE=1 brew install crimson-knight/agent-crystal/agent-crystal
  brew list --versions agent-crystal
  crystal-alpha --version
  crystal-alpha tool strict --help
)
```

If the formula has changed, review the new version and checksums before
updating the pin. The package version includes the incremental revision.

## Before changing Crystal

Read the [strict Crystal checklist](.claude/skills/strict-crystal/SKILL.md).
Any agent can follow it directly as Markdown.

1. Trace callers and existing specs. Keep valid inputs, return types and errors
   intact. Start new strict files with `# crystal: strict` on line one. Preview
   conversions with `crystal-alpha tool strict --dry-run` and a real entry file.
2. Give each parameter, return value, instance variable and collection element
   the most specific type the contract permits. Use the smallest fitting
   unsigned type for nonnegative integers. Mark actual overrides with `@[Override]`.
3. Test the limits, invalid and missing input, and each state transition.
   Format changed files, check strict diagnostics, run the relevant specs and
   exercise a caller. When editing the compiler, test with the compiler built
   from your checkout. The installed binary tests its own behavior.
4. For performance claims, report the first from-scratch release time and peak
   memory alongside a separate typed-copy count. The [measurements](.claude/skills/strict-crystal/references/measurement.md)
   show fewer copies without an established first-release speedup.
