annotation Foo
end

class Moo
  @[Foo(1)]
  @x : Int32 = 1
end

class Moo
  @[Foo(2)]
  @x : Int32 = 1

  def foo
    {% if @type.instance_vars.first.annotation(Foo)[0] == 2 %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new.foo
