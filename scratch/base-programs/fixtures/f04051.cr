require "prelude"

class Object; def not_nil!; self; end; end

def bar
  yield
end

def foo
  bar do
    $~ = "hey"
    yield
  end
end

a = nil
foo do
  a = $~
end
a.not_nil!
