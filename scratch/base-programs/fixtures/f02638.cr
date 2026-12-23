  def foo(x, *, a, @[Deprecated] b)
  end

  foo(0, a: 1, b: 2)
