class Object; def not_nil!; self; end; end

def foo
  $~ = 123
end

foo

v = $~
v || 456
