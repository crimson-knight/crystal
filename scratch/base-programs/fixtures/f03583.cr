enum Color
  Red
  Green
  Blue

  def self.red
    {{@type.constants[0]}}
  end

  def self.green
    {{@type.constants[1]}}
  end

  def self.blue
    {{@type.constants[2]}}
  end
end

Color.red.value &+ Color.green.value &+ Color.blue.value
