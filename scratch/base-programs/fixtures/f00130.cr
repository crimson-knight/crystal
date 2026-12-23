annotation Foo
end

annotation Bar
end

class Moo
  @[Bar]
  @x : Int32 = 1

  def foo
    {% unless @type.instance_vars.first.annotations(Foo).empty? %}
      1
    {% else %}
      'a'
    {% end %}
  end
end

Moo.new.foo
