lib LibC
  fun foo
end

def bar(x)
end

def baz
  LibC.foo
end

bar(baz)
