lib Test
  struct Foo
    x : Int32
  end

  type K = Foo
  fun foo : K
end

Test.foo.x = 1
