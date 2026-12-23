require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end

a = begin
      raise Ex2.new
    rescue Ex1
      1
    rescue Ex2
      2
    end

a
