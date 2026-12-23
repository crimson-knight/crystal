require "prelude"

def foo
  yield
  return
end

a = 0

begin
  foo {}
ensure
  a += 1
end

a
