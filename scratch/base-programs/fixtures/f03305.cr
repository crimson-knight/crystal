require "prelude"

a = 0
b = begin
      a = 1
      raise "Oh no!"
    rescue
      a = 3
    ensure
      a = 2
    end
b
