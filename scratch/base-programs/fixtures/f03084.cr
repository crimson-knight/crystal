class Foo
  @@var = 1

  def self.var=(@@var)
  end

  def self.var
    @@var
  end

  def var=(@@var)
  end
end

class Bar < Foo
end

ptr = Pointer(Foo).malloc(1_u64)
ptr.value = Bar.new
ptr.value.var = 2

Bar.var
