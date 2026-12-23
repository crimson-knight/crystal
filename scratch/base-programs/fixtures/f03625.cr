class Foo
  def method
    {{@type.stringify}}
  end
end

class Bar < Foo
end

Bar.new.as(Foo).method
