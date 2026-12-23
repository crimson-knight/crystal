class Foo
end

class Bar < Foo
end

class Main
  @bar : Bar

  def initialize
    @bar = Foo.new
  end
end

Main.new
