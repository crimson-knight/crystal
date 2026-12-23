require "prelude"

a = 1 == 2 ? Reference.new : nil
c = a.as(Nil)
c == nil
