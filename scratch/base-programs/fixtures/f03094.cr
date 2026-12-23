struct Refused
  def initialize(@x : Int32, @y : Int32 = Refused.default)
  end

  def self.default : Int32
    7
  end
end
