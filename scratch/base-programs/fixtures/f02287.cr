class Object; def not_nil!; self; end; end

def foo
  $~ = "hey"
  yield
end

foo do
end
$~
