def foo(&block : Int32 -> U) forall U
  block
  U
end

class Foo
  def initialize
    @x = 1
  end

  def x=(@x : Char)
  end

  def bar
    foo do |x|
      @x
    end
  end
end

z = Foo.new.bar
Foo.new.x = 'a'
z
