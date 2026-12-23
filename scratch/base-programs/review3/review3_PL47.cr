class Row
  @[Later]
  @x : Int32 = 1
  def self.marked
    {{ @type.instance_vars.first.annotations(Later).size }}
  end
end
annotation Later
end
Row.new
p Row.marked
