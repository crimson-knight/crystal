def foo
  yield
end

foo do
  macro bar
  end
end
