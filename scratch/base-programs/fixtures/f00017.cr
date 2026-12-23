abstract class Foo
  abstract def foo
end

abstract class Bar < Foo
end

class Baz < Bar
end
