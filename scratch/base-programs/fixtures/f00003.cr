abstract class Foo
  abstract def foo
end

abstract class Bar < Foo
  abstract def foo
end

class Baz < Bar
end
