require "prelude"

v = 1 || true || 1.0
(v || {v}).as(Bool | Float64)
