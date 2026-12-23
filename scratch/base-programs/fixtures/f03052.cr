class Foo(T)
  @x : T = bar

  def self.bar
    42
  end

  def x
    @x
  end
end

Foo(Int32).new.x
