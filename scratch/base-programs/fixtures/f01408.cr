class Foo
  def initialize(**attributes)
    {% for var in @type.instance_vars %}
      if arg = attributes[:{{var.name.id}}]?
        @{{var.name.id}} = arg
      end
    {% end %}
  end
end

class Bar < Foo
  def initialize(**attributes)
    @bar = true
    super
  end
end

Bar.new
