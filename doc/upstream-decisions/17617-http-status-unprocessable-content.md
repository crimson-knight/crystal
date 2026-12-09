# Upstream #17617: Add `HTTP::Status::UNPROCESSABLE_CONTENT`

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17617
- **Upstream commit:** a974ece8533ba8583a3ca1fb40a3e694d438970a (merged 2026-10-27)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

RFC 9110 (June 2022) names status 422 "Unprocessable Content". Upstream adds
`HTTP::Status::UNPROCESSABLE_CONTENT = 422` and keeps `UNPROCESSABLE_ENTITY`
as an alias of it (`src/http/status.cr`).

## Reason

Our HTTP status names follow the current HTTP standard, and Amber
applications can use the RFC 9110 name. Existing code that names
`UNPROCESSABLE_ENTITY` keeps compiling. Our `src/http/status.cr` is unchanged
from the separation point.

## Compatibility

Both constants compile and equal 422, and `HTTP::Status#description` for 422
stays "Unprocessable Entity". One visible difference: the enum member's name
for 422 becomes `UNPROCESSABLE_CONTENT`, so `HTTP::Status::UNPROCESSABLE_ENTITY.to_s`
and `#inspect` return `UNPROCESSABLE_CONTENT`. The port lane checks whether
any crystal-conformance case or Amber code reads that name, and records the
result in its pull request.
