struct Bounds
  getter low = 1
end
module App
  include Crystal
  def self.low
    Bounds.new.low
  end
end
puts App.low
