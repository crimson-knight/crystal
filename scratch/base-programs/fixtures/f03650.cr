class Foo
  @x = 1

  def default
    {{@type.instance_vars.first.default_value}}
  end
end

Foo.new.default
