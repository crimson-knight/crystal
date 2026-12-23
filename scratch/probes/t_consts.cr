@[Bounds(x: Int8::MIN..Int8::MAX)]
def f_int8(x : Int8)
end
@[Bounds(x: Int16::MIN..Int16::MAX)]
def f_int16(x : Int16)
end
@[Bounds(x: Int32::MIN..Int32::MAX)]
def f_int32(x : Int32)
end
@[Bounds(x: Int64::MIN..Int64::MAX)]
def f_int64(x : Int64)
end
@[Bounds(x: Int128::MIN..Int128::MAX)]
def f_int128(x : Int128)
end
@[Bounds(x: UInt8::MIN..UInt8::MAX)]
def f_uint8(x : UInt8)
end
@[Bounds(x: UInt16::MIN..UInt16::MAX)]
def f_uint16(x : UInt16)
end
@[Bounds(x: UInt32::MIN..UInt32::MAX)]
def f_uint32(x : UInt32)
end
@[Bounds(x: UInt64::MIN..UInt64::MAX)]
def f_uint64(x : UInt64)
end
@[Bounds(x: UInt128::MIN..UInt128::MAX)]
def f_uint128(x : UInt128)
end
@[Bounds(x: Float32::MIN..Float32::MAX)]
def f_float32(x : Float32)
end
@[Bounds(x: Float64::MIN..Float64::MAX)]
def f_float64(x : Float64)
end
@[Bounds(x: -Float32::MAX...Float32::MAX)]
def g(x : Float32)
end
@[Bounds(x: Float64::MIN_POSITIVE..Float64::EPSILON)]
def h(x : Float64)
end
