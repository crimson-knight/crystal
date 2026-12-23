require "prelude"

y = begin
      1 > 0 ? raise("Oh no!") : 0
    rescue
      2.1
    end
y.to_i
