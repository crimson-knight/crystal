module Moo
end

struct Foo
  include Moo

  def initialize(@moo : Moo)
  end
end
