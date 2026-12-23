require "prelude"

a = 1 || 2_i64 || 3_i128
a.as(Int32 | Int64)
