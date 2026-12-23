class Row
  @[Later]
  getter x : Int32 = 1
  annotation Later
  end
  def self.show
    {{ @type.instance_vars.map { |v| v.annotation(Later) ? 1 : 0 } }}
  end
end
p Row.show
