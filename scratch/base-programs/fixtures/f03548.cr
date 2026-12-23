class Reference
  def to_s : String
    {{ @type.instance_vars.last.stringify }}
  end
end

class Foo
  def initialize(@x : Int32)
  end
end

class Bar < Foo
  def initialize(@x : Int32, @y : Int32)
  end
end

(Bar.new(1, 2) || Foo.new(1)).to_s
