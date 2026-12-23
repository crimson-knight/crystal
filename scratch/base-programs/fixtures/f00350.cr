lib LibC
  struct Foo
    a : Int32
  end

  struct Bar
    a : Float64
    include Foo
  end
end

LibC::Bar.new.a
