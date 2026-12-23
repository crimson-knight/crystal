class Class
  def to_s : String
    {{ @type.name.stringify }}
  end
end

class Foo
end

class Bar < Foo
end

p = Pointer(Foo.class).malloc(1_u64)
p.value = Bar
p.value = Foo
p.value.to_s
