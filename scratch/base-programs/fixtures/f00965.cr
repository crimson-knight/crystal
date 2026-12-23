class Bar
end

@[Extern]
struct Foo
  def initialize
    @x = Bar.new
  end
end
