{% if true %}
  class Foo
    def initialize
      @x = 1
    end

    def x
      @x
    end
  end
{% end %}

Foo.new.x
