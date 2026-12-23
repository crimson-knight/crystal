require "prelude"

y = 1
x = begin
      2
    rescue
      y = 10
    end
x + y
