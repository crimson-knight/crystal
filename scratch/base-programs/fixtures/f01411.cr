class Foo
  @bar = Bar.new
  @never_nil = 1

  def initialize
    if false
      @never_nil = 2
    end
  end
end

class Bar
  @never_nil = 1

  def initialize
    if false
      @never_nil = 2
    end
  end
end

{Foo.new.@never_nil, Bar.new.@never_nil}
