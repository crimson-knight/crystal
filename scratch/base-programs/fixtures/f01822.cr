module Moo
  def initialize(x)
  end
end

class Foo
  include Moo
end

Foo.new
