class Object; def not_nil!; self; end; end

def bar
  yield
end

def foo
  bar do
    $~ = "hello"
  end
end

foo
$~
