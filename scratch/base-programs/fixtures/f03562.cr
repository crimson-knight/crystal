class Foo
  def initialize(@x : Int32, @y : Int32)
  end

  def foo : String
    {{ @type }}
    {{ Foo.instance_vars.last.name.stringify }}
  end

end

Foo.new(1, 2).foo
