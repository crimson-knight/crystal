class Foo(T)
  @x : {T, Int32, T}

  def initialize(@x : {T, Int32, T})
  end

  def x
    @x
  end
end

Foo(Char).new({'a', 1, 'b'}).x
