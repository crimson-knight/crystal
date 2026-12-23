class Foo
  @@var = 1
  @@var = 2

  def self.var
    @@var
  end
end

Foo.var
