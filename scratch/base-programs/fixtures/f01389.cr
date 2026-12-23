class Foo(T)
end

class Bar < Foo(Int32)
end

class Some
  @some = {} of Foo(Int32) => Foo(Int32)

  def some
    @some
  end
end

Some.new.some
