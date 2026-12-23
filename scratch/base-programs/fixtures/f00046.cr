module Moo
  abstract def each(& : Int32 -> _)
end

class Foo
  include Moo

  def each
    yield 1

    {% if true %}
      yield 2
    {% end %}
  end
end
