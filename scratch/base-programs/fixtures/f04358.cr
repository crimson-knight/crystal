class A
end

class B < A
end

module Foo(T)
  def self.foo
    {
      {% if T == A %} 1 {% else %} 'a' {% end %},
      {% if T != A %} 1 {% else %} 'a' {% end %},
    }
  end
end

Foo(A).foo
