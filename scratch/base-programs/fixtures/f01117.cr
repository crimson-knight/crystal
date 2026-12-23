class Foo
  def initialize
    @baz = Baz.new
    @another = 1
  end
end

class Bar < Foo
  def initialize
    super
  end
end

class BarBar < Bar
  def initialize
    @another = 2
  end
end

class Baz
end

foo = Foo.new
bar = Bar.new
