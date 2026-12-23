class Parent
end

class Child < Parent
end

def foo(x : Parent.class)
  x
end

foo(Parent || Child)
