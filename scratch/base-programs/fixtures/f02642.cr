  def foo(*, a, @[Deprecated] b = nil)
  end

  foo(a: 1, b: 2)
