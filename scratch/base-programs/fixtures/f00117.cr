annotation Foo; end
annotation Bar; end

class Moo(T)
  @[Foo]
  @[Bar]
  @x : T

  def initialize(@x : T)
  end

  def foo
    {% if @type.instance_vars.first.annotations.size == 2 %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new(1).foo
