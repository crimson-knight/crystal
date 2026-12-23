class ClsA
  @c : ClsB(Int32)

  def initialize
    @c = ClsB(Int32).new
  end

  def c
    @c
  end
end

class ClsB(T)
  @pos = 0i64

  def pos
    @pos
  end
end

foo = ClsA.new
foo.c.pos
