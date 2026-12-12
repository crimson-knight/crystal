<!-- Link the issue with Closes #N or Part of #N. Explain any exception allowed by CONTRIBUTING.md. -->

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
<!-- One row per input the change accepts: smallest valid, largest valid, and one step outside each with the exact error asserted, the spec name and any applicable standard. Include missing inputs. Docs-only changes write "None". -->

## API changes and upgrade notes
<!-- Each public method, setting or default that changed, and what a user must do on upgrade. -->

## Checklist
- [ ] I reread the issue, comments and linked pull requests or explained the permitted exception under Issue
- [ ] New public methods have doc comments and full type signatures
- [ ] The change's specs and format check pass in CI on this pull request
- [ ] Dependency changes are pinned to an exact version with a checksum, and CI actions to a commit SHA
- [ ] No debug output, secrets or unrelated files
