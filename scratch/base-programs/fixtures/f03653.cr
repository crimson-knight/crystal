class Foo
  @x = 1
  @y : Int32

  def initialize(@y)
  end

  def defaults
    {
      {{ @type.instance_vars.find { |i| i.name == "x" }.has_default_value? }},
      {{ @type.instance_vars.find { |i| i.name == "y" }.has_default_value? }},
    }
  end
end

x, y = Foo.new(2).defaults
a = 0
a &+= 1 if x
a &+= 2 if y
a
