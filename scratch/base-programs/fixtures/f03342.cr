require "prelude"

def foo
  yield
end

a = 0
b = 0

begin
  foo do
    begin
      next
    ensure
      a += 1
    end
  end
  b = a
ensure
  a += 1
end

b
