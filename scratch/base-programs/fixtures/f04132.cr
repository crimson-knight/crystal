abstract class Foo
  def self.bar(x : Bool)
    x
  end
end

class Bar < Foo
  def self.bar(x : Bool)
    super
  end
end

class Baz < Foo
  def self.bar(x : Bool)
    super
  end
end

(Foo || Bar).bar(true)
