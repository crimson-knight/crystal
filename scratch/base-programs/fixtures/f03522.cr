lib LibFoo
  type A = Void
  type B = Void
end

class Object
  def id
    crystal_type_id # this call creates a dispatch
  end
end
LibFoo::A.id &- LibFoo::B.id
