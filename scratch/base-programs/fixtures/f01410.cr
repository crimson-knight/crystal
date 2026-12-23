 class Foo
   @@foo = Foo.new

  @never_nil = 1

  def initialize
    if false
      @never_nil = 2
    end
  end
end

Foo.new.@never_nil
