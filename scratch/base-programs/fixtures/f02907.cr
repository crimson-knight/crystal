lib LibFoo
  struct Struct
    x : Int64
    y : Int64
    z : Int8
  end
end

fun foo : LibFoo::Struct
  return LibFoo::Struct.new
end

foo
