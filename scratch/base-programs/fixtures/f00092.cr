module Moo
  def bar
    1
  end
end

alias Alias = Moo

class Foo
  include Alias
end

Foo.new.bar
