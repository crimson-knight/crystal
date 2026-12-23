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
rescue Union(Baz, Union(Foo, Bar))
  x = 1
end
x
