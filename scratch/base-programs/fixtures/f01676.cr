class Foo
  macro inherited
    {% verbatim do %}
      def foo
        {{ @type }}
      end
    {% end %}
  end
end

class Bar < Foo
end

Bar.new.foo
