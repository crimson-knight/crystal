module Core(T)
  @a : Bool
end

class Base(T)
  include Core(Int32)

  @a = true
end

class Foo < Base(String)
  def a
    @a
  end
end

Foo.new.a
