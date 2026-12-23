enum Foo
  One
  Two
end

alias A = Foo | String

def foo(x : A)
  x
end

foo(:two)
