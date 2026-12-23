class Foo(A)
  @a : A

  def initialize(@a : A)
  end

  def a
    @a
  end

  class Bar(A) < Foo(A)
  end
end

Foo::Bar.new(:a).a
