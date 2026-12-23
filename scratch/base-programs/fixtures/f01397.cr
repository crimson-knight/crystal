class Foo
  @x : Int32

  def initialize(**args)
    {% @type %}
  end
end

Foo.new(x: 1)
