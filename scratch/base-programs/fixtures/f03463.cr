module Bar
end

abstract class FooBase2
end

abstract class FooBase < FooBase2
  include Bar
end

class Foo < FooBase
end

class Foo2 < FooBase2
end

f = Foo.new || Foo2.new
f.is_a?(Bar)
