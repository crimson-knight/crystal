class Gen(T)
  @value : String?

  def initialize(@value : T)
  end
end

Gen(3).new("a")
