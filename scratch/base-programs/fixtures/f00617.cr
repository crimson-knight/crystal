class Foo
  @x : Int32?

  def foo
    -> { typeof(@x) }
  end
end

Foo.new.foo
1
