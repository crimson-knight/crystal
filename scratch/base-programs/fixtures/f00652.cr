module Foo
  CONSTANT = true
end

module Moo
  include Foo
end

Moo::CONSTANT
