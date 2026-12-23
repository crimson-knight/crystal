struct Nil
  def foo
    0
  end
end

class Gen(T)
  def initialize(@value : Int32)
  end

  def foo
    @value
  end
end

a = Gen(String).new(10) || Gen(Int32).new(20)
a.as?(Gen).foo
