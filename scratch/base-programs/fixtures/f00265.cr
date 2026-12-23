def foo
  yield
end

foo do
  module Foo
  end
end
