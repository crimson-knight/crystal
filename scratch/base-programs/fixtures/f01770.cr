module Moo
  def self.foo
    1
  end
end

class Bar
  include Moo

  def self.foo
    2
  end
end

Bar || Moo
