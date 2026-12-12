<!-- Keep each heading. In Issue, link up to ten claimed issues. For a typo or broken link, replace the example with No issue: followed by at least three words on that line. -->

## Issue
Closes #<!-- number -->

## What
<!-- One to three sentences naming the types, methods or settings this changes. -->

## Why
<!-- The problem and its evidence (failing spec, measurement, report), readable without opening the issue. -->

## Scope
<!-- Start with one of: docs-only / test-only / no behavior change / refactor / additive / changes behavior in <named area>. -->

## Files in reading order
<!-- The file that explains the shape first, related files together, one line each: `path`: what changed. Every changed file appears here. -->

## How to verify
**Before:** <!-- what happened on the parent commit -->
**After:** <!-- what happens now, and the command or spec that shows it -->

## Testing
<!-- Each new or changed spec and what it covers. A deleted or loosened spec: the reason and its same-layer replacement. Results that ran only on your machine are labeled unverified. -->

**Boundaries** (for every new or changed behavior):
<!-- One row per input the change accepts: smallest valid, largest valid, and one step outside each with the exact error asserted. Docs-only changes write "None". -->

## API changes and upgrade notes
<!-- Each public method, setting or default that changed, and what a user must do on upgrade. -->

## Checklist
- [ ] I read the issue, its comments and linked pull requests again just before opening this
- [ ] New public methods have doc comments and full type signatures
- [ ] The change's specs and format check pass in CI on this pull request
- [ ] Dependency changes are pinned to an exact version with a checksum, and CI actions to a commit SHA
- [ ] No debug output, secrets or unrelated files
