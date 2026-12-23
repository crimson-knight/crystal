lib LibMylib
  struct Struct
    x : Int32
    y : Int32
    z : Int32
    w : Int32
    a : Int32
  end
end

f = ->{
  s = LibMylib::Struct.new
  s.x = 1
  s.y = 2
  s.z = 3
  s.w = 4
  s.a = 5
  s
}

s = f.call
s.x &+ s.y &+ s.z &+ s.w &+ s.a
