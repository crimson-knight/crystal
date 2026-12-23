x = uninitialized Array(Int32)
y : Int32 | String = 1
z = ->(a : Int32, b : Proc(Int32)) : Int32 { a }
w = Pointer(Int32).null
q = {a: Int32.class}
z.call(1, ->{ 1 })
