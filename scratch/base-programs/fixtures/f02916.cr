lib LibC
  struct ScalarEvent
    x : Int32
  end

  union EventData
    scalar : ScalarEvent
  end

  struct Event
    data : EventData
  end
end

e = Pointer(LibC::Event).malloc(1_u64)
e.value.data.scalar.x
