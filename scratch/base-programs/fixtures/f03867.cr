class Foo
  @@a = 1

  def self.a_ptr
    pointerof(@@a)
  end

  def self.a
    @@a
  end
end

Foo.a_ptr.value = 2
Foo.a
