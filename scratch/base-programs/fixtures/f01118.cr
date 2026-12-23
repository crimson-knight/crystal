class Foo
  def initialize
    @baz = Baz.new
    @another = 1
  end
end

class Bar < Foo
  def initialize(x = 1)
    super()
  end
end

class Baz
end

foo = Foo.new
bar = Bar.new(1)
