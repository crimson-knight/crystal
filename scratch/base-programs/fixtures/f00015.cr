abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo
  end
end

class Baz < Bar
end
