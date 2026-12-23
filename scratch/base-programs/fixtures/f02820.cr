require "nil"
require "value"

def foo
  yield
  1
end

x = foo do
  break if 1 == 1
end

x.nil?
