def foo(x)
end

def bar(*args, **opts)
  foo
end

bar(1, **{y: "", z: true})
