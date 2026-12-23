class Gen(T)
  def self.new
    Gen(T).new
  end
end

class Foo
  @x = Gen.new
end
