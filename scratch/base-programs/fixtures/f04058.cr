class Object; def not_nil!; self; end; end

def foo
  $~ = "foo"
end

def bar
  yield
end

bar do
  foo
end

v = $~
if v
  v
else
  "bar"
end
