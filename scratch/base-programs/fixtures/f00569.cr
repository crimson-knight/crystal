class Foo
  @@var = 1
end

class Bar < Foo
  def self.var
    @@var
  end
end

Bar.var
