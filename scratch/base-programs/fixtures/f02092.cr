class Foo
end

def foo(&block : Foo.class -> Foo)
  block
end

foo { |x| x.new }
