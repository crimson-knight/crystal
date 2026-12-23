annotation Foo
end

class Moo
  @[Foo]
  @[Foo]
  @x : Int32 = 1

  def foo
    {% if @type.instance_vars.first.annotations(Foo).size == 2 %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new.foo
