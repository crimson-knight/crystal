FOO = Foo.new

class Foo
  A = Bar.new

  def initialize
    A
  end
end

class Bar
end

FOO
