require "prelude"

class Foo < Exception
end

def foo
  raise Foo.new
end

def bar(x)
  1
end

begin
  foo
  2
rescue ex : Foo
  bar(ex)
end
