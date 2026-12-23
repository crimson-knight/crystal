class Row
  @[Later]
  @@count : Int32 = 0

  def self.count
    @@count
  end
end

annotation Later
end

p Row.count
