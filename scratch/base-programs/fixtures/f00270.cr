def foo
  yield
end

foo do
  enum Foo
    A
  end
end
