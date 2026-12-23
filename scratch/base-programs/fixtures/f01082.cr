require "prelude"

def bar
  bar
end

def foo
  a = 1 || nil
  unless a
    raise "Oh no #{bar}"
  end
  a + 2
end

foo
