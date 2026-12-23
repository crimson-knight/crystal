module Foo::Bar
end

module Baz
  module Foo::Bar
  end
end

Baz::Foo::Bar
