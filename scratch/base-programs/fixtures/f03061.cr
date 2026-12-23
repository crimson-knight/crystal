class Foo
  @@foo = 1

  def foo
    @@foo
  end
end

Foo.new.foo
