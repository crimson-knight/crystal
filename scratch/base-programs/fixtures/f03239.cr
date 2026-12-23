struct Nil; def object_id; 0_u64; end; end
class Foo; end
class Bar; end

f = 1 == 1 ? nil : (Foo.new || Bar.new)
f.object_id
