class Some
  def initialize
    @a = 1
    @b = 2
  end

  def initialize
    previous_def
    @b = @a
  end

  def a
    @a
  end

  def b
    @b
  end
end

Some.new.a + Some.new.b
