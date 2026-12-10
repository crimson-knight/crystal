# Upstream decisions

crystal-alpha takes nothing from upstream Crystal automatically
(see [SEPARATION.md](../../SEPARATION.md)). Each upstream change we consider
gets one record here, stating whether we adopt or decline it and why.

The records live under `doc/`, with the other maintained documents. `./docs`
is where `crystal docs` and `make docs` write the generated API reference,
which `.gitignore` leaves out and `make clean` deletes.

## File names

- An upstream pull request: `<PR number>-<topic>.md`, for example
  `17997-http-request-hostname-byte-offset.md`.
- An upstream commit without a pull request:
  `commit-<first 12 characters of the commit id>-<topic>.md`.

## Format

```markdown
# Upstream #<number>: <upstream title>

- **Upstream PR:** <link>
- **Upstream commit:** <full commit id> (merged <YYYY-MM-DD>)
- **Decision:** adopt | decline
- **Decided:** <YYYY-MM-DD>
- **Port:** <who ports it and where, or "none" for a decline>

## What upstream changed

## Reason

## Compatibility
```

- **The `Decision` line** holds exactly `adopt` or `decline`.
  `scripts/upstream_reference_report.sh` reads it.
- **Compatibility** says how the change affects programs that compile and run
  on Crystal 1.22.x, which the crystal-conformance suite checks.
- **An adopted change is ported as a new commit of ours.** The
  `no-upstream-merge` check in `fork-ci.yml` fails a pull request that carries
  upstream's own commit.
