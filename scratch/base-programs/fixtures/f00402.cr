def foo(x)
end

def bar(**opts)
  foo
end

bar(**{y: 1, z: ""})
