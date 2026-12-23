def foo
  yield

  foo do
  end
end

foo {}
