require "prelude"

class Foo; end
class Bar < Foo; end
class Baz < Foo; end

a = Baz || Bar || Foo
a.to_s
