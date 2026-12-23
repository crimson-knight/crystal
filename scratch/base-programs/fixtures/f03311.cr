require "prelude"

def foo2(x)
  begin
    yield
  ensure
    x.value = 1
  end
end

def bar2(y)
  foo2(y) do
    return if 1 == 1
  end
end

x = 0
bar2(pointerof(x))
x
