class Foo
  private def x=(x)
    x
  end

  def foo
    self.x = 1
  end
end

Foo.new.foo
