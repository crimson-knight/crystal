class Foo
  @@var2 : Int32
  @@var2 = @@var &+ 1

  @@var = 41

  def self.var2
    @@var2
  end
end

Foo.var2
