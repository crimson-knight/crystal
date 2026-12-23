class Foo
  def inspect : String
    {{@type.name.stringify}}
  end
end

class Bar < Foo
end

class Foo
  def inspect
    "OH NO"
  end
end

Bar.new.inspect
