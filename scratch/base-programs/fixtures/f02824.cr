require "prelude"

def foo
  while true
    yield
    a = 3
  end
end

def bar
  foo do
    return 1
  end
end

bar.to_i
