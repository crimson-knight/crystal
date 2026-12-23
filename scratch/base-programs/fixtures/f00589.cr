class Foo
  @x : Int32?

  def foo
    -> { @x }
  end
end

Foo.new.foo
1
