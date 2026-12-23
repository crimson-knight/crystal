require "prelude"

class Ex1 < Exception; end
class Ex2 < Exception; end

x = 0
begin
  raise Ex2.new
rescue Ex1 | Ex2
  x = 1
end
x
