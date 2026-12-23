x = Foo.var

class Foo
  @@var = 42

  def self.var
    @@var
  end
end

x
