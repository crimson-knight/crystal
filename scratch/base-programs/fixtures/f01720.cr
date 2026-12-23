class Foo
  macro method_missing(call)
    1
  end
end

def bar
  foo = Foo.new
  with foo yield
end

bar do
  baz
end
