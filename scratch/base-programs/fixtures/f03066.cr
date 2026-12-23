class Foo
  @@var : Int32
  @@var = begin
    a = class_method
    a &+ 3
  end

  def self.var
    @@var
  end

  def self.class_method
    1 &+ 2
  end
end

Foo.var
