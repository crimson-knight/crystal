module Lala
  def lala
    @x = 'a'
  end
end

class Foo
  include Lala
end

class Bar < Foo
  include Lala

  def initialize
    @x = 1
  end
end

b = Bar.new
f = Foo.new
f.lala
