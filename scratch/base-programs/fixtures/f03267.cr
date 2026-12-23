def foo(y : Float64)
  y.to_i!
end

def bar(x : Float64, **args)
  foo(**args)
end

bar(x: 1, y: 2.0)
