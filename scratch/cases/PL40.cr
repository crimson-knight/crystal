annotation Foo
end
@[Foo(begin; @[Bounds(x: 1..2)]; 1; end)]
def read
end
