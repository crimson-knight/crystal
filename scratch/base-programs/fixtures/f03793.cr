class Foo
  def self.new
    42
  end
end

class Bar < Foo
  def self.new(x)
    x
  end
end

Bar.new
