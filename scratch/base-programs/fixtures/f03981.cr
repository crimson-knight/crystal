lib LibC
  fun putchar(character : Int32) : Int32
end

fun main(argc : Int32, argv : UInt8**) : Int32
  LibC.putchar(54)
  LibC.putchar(10)
  0
end
