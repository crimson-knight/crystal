class Foo
  def foo
    if @a
      x = @a
    end
    @a = 2
  end
end

foo = Foo.new
foo.foo
