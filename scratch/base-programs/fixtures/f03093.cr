struct Refused
  def initialize(@x : Int32)
  end

  def self.new(x : Int32) : Refused
    instance = Refused.allocate
    instance.initialize(x &+ 1)
    instance
  end
end
