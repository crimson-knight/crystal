PI_LIMIT = 3.5_f32
@[Bounds(a: 0..1, b: -0.0...1.5, c: 0.0..PI_LIMIT, d: [0.5, 2, -0.25], e: 0.0...3.5, f: Float64::MIN..Float64::MAX)]
def read(a : Float64, b : Float32, c : Float64, d : Float64, e : Float32, f : Float64)
  a
end
puts read(0.5, 0.5_f32, 1.0, 0.5, 1.0_f32, 1.0)
