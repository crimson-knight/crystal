require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end

p = 0
x = begin
      begin
        raise Ex1.new
      rescue Ex2
        p = 1
        1
      end
    rescue
      2
    end

x
