lib LibC
  struct Bar
    include Foo
  end
end

LibC::Bar.new.a
