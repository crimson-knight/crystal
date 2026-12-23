require "prelude"

y = 1
x = 1
x = begin
      raise "Oh no!"
      y = 10
    rescue
      y = 3
    end
x + y
