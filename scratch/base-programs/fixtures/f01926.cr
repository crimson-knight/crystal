class Foo
  @foo : Int32

  def foo
    @foo
  end
end

Foo.new.foo
