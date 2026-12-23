x = uninitialized Int32[4]
pointerof(x.@buffer).value = 12345
(pointerof(x).as(Void*) + offsetof(Int32[4], @buffer).to_i64).as(Int32*).value == x.@buffer
