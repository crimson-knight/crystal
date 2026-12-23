class Foo; end

class Bar < Foo; end

def foo : Foo.class # offending return type restriction
  Bar
end

foo
