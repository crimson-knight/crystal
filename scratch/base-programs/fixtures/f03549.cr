class Foo
  def initialize(@x : Int32)
  end

  def to_s : String
    {{@type.name.stringify}}
  end
end

foo = Foo.new(1)
foo.to_s
