require "prelude"
class Foo
end

class Bar < Foo
end

a = [] of Array(Foo)
a.push [Foo.new, Bar.new]
1
