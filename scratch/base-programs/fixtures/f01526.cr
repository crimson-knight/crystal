lib LibFoo
  struct Bar
  end

  fun foo(x : Bar*)
end

bar = LibFoo::Bar.new
LibFoo.foo(bar)
