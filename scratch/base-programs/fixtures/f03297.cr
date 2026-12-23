require "prelude"

y = 1
x = 1

x = begin
      y == 1 ? raise("Oh no!") : nil
      y = 10
    rescue
      y = 4
    end
x + y
