require "prelude"

class Foo; end
class Bar < Foo; end
class Baz < Foo; end

a = Bar || Foo || Baz
a.to_s
