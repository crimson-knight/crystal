require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end

a = begin
      raise "Oh no!"
    rescue Ex1
      1
    rescue Ex2
      2
    rescue
      3
    end

a
