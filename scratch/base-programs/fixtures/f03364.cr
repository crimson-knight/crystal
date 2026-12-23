require "prelude"

module Foo; end
module Bar; end
module Baz; end

class Ex < Exception
  include Foo
end

x = 0
begin
  raise Ex.new("oh no")
rescue Union(Bar, Baz)
  x = 1
rescue
  x = 2
end
x
