class Foo
  @x : Int32 = bar

  def self.bar
    1
  end

  def x
    @x
  end
end

Foo.new.x
