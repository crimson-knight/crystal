class Foo
  def foo
    1
  end
end

class Bar
  @foo = Foo.new

  def foo
    ->@foo.foo
  end
end

Bar.new.foo
