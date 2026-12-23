abstract class Foo
  abstract def foo
end

class Bar < Foo
  def foo
    1
  end
end

class Baz < Foo
end

(Bar.new || Baz.new).foo
