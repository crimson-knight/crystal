class Object; def not_nil!; self; end; end

def baz
  $~ = "bye"
end

def foo
  baz
  yield
  $~
end

foo do
end
