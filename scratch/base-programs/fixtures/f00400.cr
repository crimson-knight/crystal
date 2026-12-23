def foo(x)
end

def bar(*args)
  foo
end

bar(1, *{"", true})
