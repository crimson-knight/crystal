class Foo
  @x : Int32

  def initialize
    {% for ivar in @type.instance_vars %}
      @{{ivar}} = 0
    {% end %}
  end
end

Foo.new
