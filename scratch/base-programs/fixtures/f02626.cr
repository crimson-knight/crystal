class Foo
  @[Deprecated]
  def initialize(*, a)
  end
end

Foo.new(a: 2)
