class Row
  @[Later(key: "y")]
  property x : Int32 = 1
end
annotation Later
end
class Row
  def self.show
    {{ @type.instance_vars.map { |v| [v.name.stringify, v.annotation(Later) ? 1 : 0] } }}
  end
end
p Row.show
