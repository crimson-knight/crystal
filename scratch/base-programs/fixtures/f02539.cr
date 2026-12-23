require "prelude"

abstract class Foo
end

class Bar < Foo
end

class Baz < Foo
end

bar = Bar.new || Baz.new
baz = bar.class.allocate
