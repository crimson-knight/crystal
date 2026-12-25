# Upstream #18132: Fix `BigInt#%(Int::Primitive)` when divisor is negative

- **Upstream PR:** [crystal-lang/crystal#18132](https://github.com/crystal-lang/crystal/pull/18132)
- **Upstream commit:** 34b199d926d816b3de85713ab829b4136b9c877d (merged 2026-12-11)
- **Decision:** adopt
- **Decided:** 2026-12-19
- **Port:** crimson-knight, [fork issue #99](https://github.com/crimson-knight/crystal/issues/99)

## What upstream changed

For a negative primitive divisor, GMP computes the remainder of the negated
dividend by the positive magnitude. Negating that remainder gives the floored
remainder for the original operands.

## Reason

This is the same sign rule the fork uses for `divmod`. The pure engine already
implements it directly. Both wrappers must satisfy `a == (a // b) * b + a % b`.

## Compatibility

Crystal 1.22.3 returns `-1` for `BigInt.new(-5) % -3`. Both builds now return
`-2`, matching a `BigInt` divisor. Exact multiples still return zero. See the
upgrade note in [the changelog](../../CHANGELOG.md).
