def foo
  yield
end

foo do
  def bar
  end
end
