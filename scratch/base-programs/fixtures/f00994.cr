class Maybe(T)
end

class Nothing < Maybe(Int32)
  def initialize
  end
end

Nothing.new
