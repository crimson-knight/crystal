require "prelude"

a = 1 || 2_i64
a.as(Int32 | Int64 | Int128)
