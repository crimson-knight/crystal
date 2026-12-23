  def bar(@[Deprecated] x)
  end

  def foo(a, @[Deprecated] b = bar(a))
  end

  foo(1, 2)
