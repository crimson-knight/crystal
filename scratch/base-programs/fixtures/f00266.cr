def foo
  yield
end

foo do
  lib LibFoo
  end
end
