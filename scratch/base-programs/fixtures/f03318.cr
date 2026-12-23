require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end

x = 0
begin
  raise Ex1.new
rescue Ex1 | Ex2
  x = 1
end
x
