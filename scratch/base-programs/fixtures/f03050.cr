class Foo
  @x : Int32 = bar

  def self.bar
    42
  end

  def x
    @x
  end
end

Foo.new.x
