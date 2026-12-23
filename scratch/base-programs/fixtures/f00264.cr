def foo
  yield
end

foo do
  class Foo
  end
end
