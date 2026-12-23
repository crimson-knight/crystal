require "prelude"

a = 1 || 'a'
b = a.as(Int32)
b.abs
