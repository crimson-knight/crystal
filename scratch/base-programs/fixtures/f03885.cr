class Foo
end

class Bar < Foo
end

f = Foo.allocate || Bar.allocate
f.crystal_type_id == Foo.allocate.crystal_type_id
