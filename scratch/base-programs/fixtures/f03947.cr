require "prelude"

module Foo
  def self.blah
    1
  end
  H = ->{ blah }
end

Foo::H.call
