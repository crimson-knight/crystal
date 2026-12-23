struct Enum
  def self.new(x : String)
    new(1)
  end
end

enum Color
  Red
  Green
  Blue
end

color = Color.new("foo")
color.value
