lib LibFoo
  struct Struct
    x : Int8
    y : Int16
  end
end

fun foo : LibFoo::Struct
  return LibFoo::Struct.new
end

foo
