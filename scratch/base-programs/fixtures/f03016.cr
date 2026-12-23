require "prelude"

class Foo; end
class Bar < Foo; end
class Baz < Foo; end

a = Foo || Bar || Baz
a.to_s
