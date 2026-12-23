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

def foo
  e = Pointer(LibC::Event).malloc(1_u64)
  yield e.value.data
end

foo do |data|
  data.scalar.x
end
