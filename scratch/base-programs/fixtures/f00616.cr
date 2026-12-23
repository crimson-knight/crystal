lib LibFoo
  fun foo(->)
end

x = 0
LibFoo.foo(->{
  x = ->(data : Int32) {
    data
  }
})
