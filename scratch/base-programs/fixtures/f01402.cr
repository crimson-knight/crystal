class Foo
  def initialize(@x : Int32)
  end
end

class Bar < Foo
  def initialize(x)
    super
    {% for ivar in @type.instance_vars %}
    {% end %}
  end
end

Bar.new(1)
