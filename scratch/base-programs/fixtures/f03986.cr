class Foo(T)
  def foo
  end
end

Foo(Int32).new.responds_to?(:bar)
