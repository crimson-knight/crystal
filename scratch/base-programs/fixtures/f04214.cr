class Foo
end

class Bar < Foo
end

def foo(x)
  1
end

def foo(x : Bar)
  2
end

def lala
  1 == 2 ? nil : Foo.new || Bar.new
end

x = lala
foo(x)
