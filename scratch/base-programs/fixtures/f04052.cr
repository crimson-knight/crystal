require "prelude"

class Object; def not_nil!; self; end; end

def foo
  $~ = "hey"
  yield
end

a = nil
foo {}
$~
