class Bar
  def initialize(@x : Int32)
  end

  def x
    @x
  end
end

class Foo
  @@a = Bar.new(1)

  def self.a_ptr
    pointerof(@@a)
  end

  def self.a
    @@a
  end
end

Foo.a_ptr.value = Bar.new(2)
Foo.a.x
