lib LibC
  struct Foo
    {% if flag?(:some_flag) %}
      a : Int32
    {% else %}
      a : Float64
    {% end %}
  end
end

LibC::Foo.new.a
