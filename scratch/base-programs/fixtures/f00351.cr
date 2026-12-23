lib LibC
  struct Foo
    a : Int32
  end

  struct Bar
    include Foo
    a : Float64
  end
end

LibC::Bar.new.a
