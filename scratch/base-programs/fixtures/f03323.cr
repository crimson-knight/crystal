require "prelude"

class Ex1 < Exception; end

x = 1
y = begin
      raise Ex1.new
    rescue ex
      x = 2
    else
      x = 3
    end
y
