lib Intrinsics
  fun sadd_i32_with_overflow = "llvm.sadd.with.overflow.i32"(a : Int32, b : Int32) : {Int32, Bool}
end

x, o = Intrinsics.sadd_i32_with_overflow(1, 2)
x
