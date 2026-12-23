class Foo
  @x : Int32

  def initialize
    {% begin %}
      {% @type %}
      @x = 1
    {% end %}
  end

  def initialize(x)
    {% begin %}
      {% @type %}
      @x = x
    {% end %}
  end

  def x
    @x
  end
end

Foo.new
Foo.new(1).x
