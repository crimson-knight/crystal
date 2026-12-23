  def foo(*, a, @[Deprecated] **opts)
  end

  foo(a: 1, bad: 2)
