module Foo
  def self.foo
    1
  end
end

class Bar
  include Foo
end

Bar.foo
