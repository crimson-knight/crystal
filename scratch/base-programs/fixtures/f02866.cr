require "prelude"

class Bar(T)
end

class Foo(K)
  @foo : Nil

  def foo
    Array(typeof(yield @foo.not_nil!)).new
  end
end

Foo(Int32).new.foo { |k| k + 1 }.to_s
