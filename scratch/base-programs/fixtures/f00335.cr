def capture(&block)
  block
end

abstract class Foo
end

class Bar(Input) < Foo
  def method
  end

  def foo
    capture do
      self.method
      Baz(Input)
    end
  end
end

class Baz(Input) < Bar(Input)
end

foo = Bar(Bool).new.as(Foo)
foo.foo
