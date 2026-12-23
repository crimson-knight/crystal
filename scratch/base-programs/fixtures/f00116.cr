annotation Foo; end
annotation Bar; end

class Moo
  @[Foo]
  @[Bar]
  @x : Int32 = 1

  def foo
    {% if @type.instance_vars.first.annotations.size == 2 %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new.foo
