annotation Later
end
class Row
  @[Later]
  def initialize
    @x = 1
  end
end
class Row
  def self.show
    {{ @type.instance_vars.map { |v| [v.name.stringify, v.annotation(Later) ? 1 : 0] } }}
  end
end
p Row.show
