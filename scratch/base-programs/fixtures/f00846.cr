class Foo
  @x : Int32

  def initialize(**options)
    @x = options[:x]
  end

  def x
    @x
  end
end

Foo.new(x: 1).x
