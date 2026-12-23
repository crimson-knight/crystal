x = ->(n : Int32) { n &+ 1 }
y : Proc(Int32, Int32)? = ->(n : Int32) { n &+ 2 }
captured = 40
z = ->(n : Int32) { captured &+ n }
{x, y, z}
