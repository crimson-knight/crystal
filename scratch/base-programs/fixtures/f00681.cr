class Foo
end

def foo(x : ::Foo) forall Foo
end

foo(1)
