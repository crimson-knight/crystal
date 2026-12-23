require "prelude"

def foo
  if 1 == 1
    'a'
  else
    1
  end
end

def bar
  elems = foo
  if elems.is_a?(Char)
    raise "No!"
  end
  elems
end

bar
