class Foo
  @x : Int32

  def initialize
    {% for ivar in @type.instance_vars %}
    {% end %}
  end
end

Foo.new
