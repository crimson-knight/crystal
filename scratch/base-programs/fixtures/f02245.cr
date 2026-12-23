class Foo(T)
end

alias NestedParams = Nil | Foo(NestedParams)

class Bar(X)
end

def bar(other : Bar(Y)) forall Y
  'a'
end

h1 = Bar(NestedParams).new
bar(h1)
