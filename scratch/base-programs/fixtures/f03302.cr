require "prelude"

a = 0
b = begin
      a = 1
    rescue
      a = 3
    ensure
      a = 10
    end
a
