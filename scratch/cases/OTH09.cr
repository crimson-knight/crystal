module MyDomain
  class ArgumentError < Exception
  end

  @[Bounds(a: {1..2, "bad a"}, b: {1..2, ArgumentError, "bad b"})]
  def self.pick(a : Int32, b : Int32)
  end
end
