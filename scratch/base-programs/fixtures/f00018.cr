abstract class Foo
  abstract def foo
end

module Moo
  def foo
  end
end

class Bar < Foo
  include Moo
end
