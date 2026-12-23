struct Int32
  def self.new(x : Int32)
    x
  end
end

class Foo(T)
end

class Bar(U) < Foo(U)
  @x = T.new(0)
end

Bar(Int32).new.@x
