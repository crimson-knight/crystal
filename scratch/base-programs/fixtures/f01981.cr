class Foo(T)
  def foo
    1
  end

  def foo
    previous_def
  end
end

Foo(Int32).new.foo
