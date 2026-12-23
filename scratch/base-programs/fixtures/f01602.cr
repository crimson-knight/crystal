  module Foo
    macro included
      {% raise "noooo" %}
    end
  end

  include Foo
