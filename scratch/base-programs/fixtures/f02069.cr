lib LibFoo
  fun foo(x : ->) : Int32
end

a = 1
LibFoo.foo ->{
  typeof(a)
  2
}
