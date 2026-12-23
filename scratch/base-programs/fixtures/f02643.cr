  def foo(a, @[Deprecated] b = nil, c = nil)
  end

  foo(1)
  foo(1, c: 3)
