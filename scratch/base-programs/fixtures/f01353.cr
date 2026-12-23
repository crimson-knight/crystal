{% for name in %w(Foo) %}
  class {{name.id}}
    def initialize
      @x = 1
    end

    def x
      @x
    end
  end
{% end %}

Foo.new.x
