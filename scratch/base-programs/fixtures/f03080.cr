class Foo
  @@var = 1

  def self.var
    @@var
  end

  def self.var=(@@var)
  end
end

class Bar < Foo
end

Foo.var = 2

Bar.var
