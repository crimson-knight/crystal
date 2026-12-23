fun foo : Void
end

def bar
  yield
  foo
end

bar {}
