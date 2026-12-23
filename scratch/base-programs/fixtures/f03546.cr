class Foo
  def initialize(@x : Int32)
  end

  def to_s : String
    {{ @type.instance_vars.first.stringify }}
  end
end

foo = Foo.new(1)
foo.to_s
