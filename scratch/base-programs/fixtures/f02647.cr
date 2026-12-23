  def bar(@[Deprecated] x)
  end

  def foo(@[Deprecated] b = bar(1))
  end

  foo
