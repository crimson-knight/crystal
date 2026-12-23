require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end
class Ex3 < Ex1; end

x = 0
begin
  raise Ex3.new
rescue Ex1
  x = 1
end
x
