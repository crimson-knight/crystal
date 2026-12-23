class Foo; end

def foo(var)
  if var.is_a?(Foo | Nil)
    var2 = var
    1
  else
    2
  end
end

var = "hello" || Foo.new || nil
foo(var)
