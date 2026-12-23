require "prelude"

class Ex1 < Exception; end

a = 0
b = begin
      begin
        a = 1
        raise "Oh no!"
      rescue Ex1
        a = 2
      ensure
        a = 3
      end
    rescue
      4
    end
b
