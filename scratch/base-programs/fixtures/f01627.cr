struct Nil
  def method(x : Problem)
    0
  end
end

class Foo
  def method(x : Problem) : Int32
    {% for ivar in @type.instance_vars %}
      @{{ivar.id}}.method(x)
    {% end %}
    42
  end
end

class Problem
end

module Moo
  class Problem
  end

  class Bar < Foo
    @foo : Foo?
  end
end

Moo::Bar.new.method(Problem.new)
