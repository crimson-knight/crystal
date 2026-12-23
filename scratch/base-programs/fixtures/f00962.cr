module Moo
  @x = uninitialized Int32

  def x
    @x
  end
end

@[Extern]
struct Foo
  include Moo
end

Foo.new.x
