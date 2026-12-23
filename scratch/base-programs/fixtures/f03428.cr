class Foo
  A = [1]

  macro finished
    {% A[0] = A[0] + 1 %}
  end

  macro finished
    {% A[0] = A[0] * 2 %}
  end

  macro finished
    def self.foo
      {{ A[0] }}
    end
  end
end

Foo.foo
