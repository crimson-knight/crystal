class Foo
  def initialize
    @x = begin
      'a'
      1
    end
  end

  def x
    @x
  end
end

Foo.new.x
