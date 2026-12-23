class Foo
  @x : Int32
  @y : Int32

  def initialize
    {% for ivar in @type.instance_vars %}
      @{{ivar}} = 0
    {% end %}
  end

  def initialize(@x, @y)
  end
end

Foo.new
