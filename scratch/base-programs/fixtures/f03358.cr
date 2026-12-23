require "prelude"

module Foo; end

class Ex1 < Exception
  include Foo
end

x = 0
begin
  raise Ex1.new
rescue Foo
  x = 1
end
x
