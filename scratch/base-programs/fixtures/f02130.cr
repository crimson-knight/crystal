module Moo
end

abstract struct Foo
  include Moo

  def initialize(@moo : Moo)
  end
end
