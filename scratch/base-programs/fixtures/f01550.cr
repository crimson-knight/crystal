lib LibFoo
  struct Foo
    {% begin %}
      x : Int32
    {% end %}
  end
end

LibFoo::Foo.new.x
