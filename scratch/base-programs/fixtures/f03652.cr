module Moo
  @moo = 10
end

class Foo
  include Moo

  def foo
    {{ @type.instance_vars.first.default_value }}
  end
end

class Bar < Foo
end

Bar.new.foo
