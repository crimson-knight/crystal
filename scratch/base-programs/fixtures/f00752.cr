abstract class Foo
end

class Bar < Foo
  def bar
    1
  end
end

class Baz < Foo
end

f = Bar.new || Baz.new
f.bar
