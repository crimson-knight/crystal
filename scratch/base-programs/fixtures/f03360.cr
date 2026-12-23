require "prelude"

module Foo; end
module Bar; end

class Ex1 < Exception
  include Foo
end

class Ex2 < Exception
  include Bar
end

x = 0
begin
  raise Ex1.new
rescue Foo | Bar
  x = 1
end
x
