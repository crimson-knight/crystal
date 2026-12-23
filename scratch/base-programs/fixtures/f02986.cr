class List
  def initialize
    @last = 0
  end

  def foo
    @last = 1
    @last.to_f
  end
end

l = List.new
l.foo
