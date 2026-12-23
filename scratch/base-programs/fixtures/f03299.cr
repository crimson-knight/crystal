require "prelude"

x = begin
      1
    rescue
      2.1
    end
x.to_i
