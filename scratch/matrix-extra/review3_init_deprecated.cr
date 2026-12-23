class Row
  @[Deprecated("x")]
  def initialize(@x : Int32)
  end
  def self.show
    {{ @type.instance_vars.map { |v| v.annotation(Deprecated) ? 1 : 0 } }}
  end
end
p Row.show
