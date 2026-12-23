abstract class Foo
  abstract def hi
end

class Bar < Foo
  def hi
    42
  end
end

Bar.new.as(Void*).as(Foo).hi
