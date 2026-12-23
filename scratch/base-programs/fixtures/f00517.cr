class Foo
  def initialize(@method : Int32?)
  end

  def method
    @method
  end
end

class Bar < Foo
  def initialize
    super(method)
  end
end

Bar.new.method
