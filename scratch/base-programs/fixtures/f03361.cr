require "prelude"

module Foo; end
module Bar; end

class Ex < Exception
  include Foo
end

x = 0
begin
  begin
    raise Ex.new("oh no")
  rescue Bar
    x = 1
  end
rescue ex
  x = 2
end
x
