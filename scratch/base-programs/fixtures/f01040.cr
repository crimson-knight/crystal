class Reference
  def foo
    {{ @type.name.stringify }}
  end
end

class At
end

class Bt(T) < At
end

a = Pointer(At).malloc(1_u64)
a.value = Bt(Int32).new
a.value.foo
