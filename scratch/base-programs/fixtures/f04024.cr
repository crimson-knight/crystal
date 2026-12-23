lib LibProbe
  struct Holder
    values : Float32x4*
  end

  fun probe(values : Float32x4*, count : Int32) : Float32x4*
  fun probe_callback(callback : Float32x4* -> Int32) : Int32
end
