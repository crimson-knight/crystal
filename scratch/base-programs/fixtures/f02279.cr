abstract struct Foo
end

struct Child1 < Foo
end

struct Child2 < Foo
end

instance_sizeof(Foo)
