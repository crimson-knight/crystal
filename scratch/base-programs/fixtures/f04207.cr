require "prelude"

class Foo
end

class Bar < Foo
end

a = Foo.new || Bar.new
a.to_s
