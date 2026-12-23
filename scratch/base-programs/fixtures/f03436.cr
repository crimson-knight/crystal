require "prelude"

def foo
  x = 1 || nil
  if x
  else
    return 0
  end

  x + 1
end

foo
