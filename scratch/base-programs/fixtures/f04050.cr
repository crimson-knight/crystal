require "prelude"

class Object; def not_nil!; self; end; end

def foo
  $~ = "hey"
  yield
end

a = nil
foo do
  a = $~
end
a.not_nil!
