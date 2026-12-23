lib LibMylib
  struct Struct
    x : Int64
    y : Int64
    z : Int64
  end
end

a = 1
f = ->(s : LibMylib::Struct) {
  a
}

s = LibMylib::Struct.new
f.call(s)
