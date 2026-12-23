require "prelude"

def foo(x)
  begin
    return 0 if 1 == 1
  ensure
    x.value = 1
  end
end

x = 0
foo(pointerof(x))
x
