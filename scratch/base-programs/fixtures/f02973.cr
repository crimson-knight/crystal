class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    2
  end
end

Foo.new.as(Foo).foo
