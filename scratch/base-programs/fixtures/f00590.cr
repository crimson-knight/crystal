class Foo
  def foo
    -> { @x = 1 }
  end
end

Foo.new.foo
1
