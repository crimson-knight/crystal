class Foo
  def foo
    1
  end
end

class Bar < Foo
  def foo
    super
  end
end

Bar.new.foo
