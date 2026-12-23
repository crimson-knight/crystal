annotation Foo
end

class Moo(T)
  @[Foo]
  @x : T

  def initialize(@x : T)
  end

  def foo
    {% if @type.instance_vars.first.annotation(Foo) %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new(1).foo
