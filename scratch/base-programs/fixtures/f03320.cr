require "prelude"

x = 1
y = begin
    rescue ex
      x = 2
    else
      x = 3
    end
x
