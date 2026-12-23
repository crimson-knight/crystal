def foo(x : Int32.class)
  1_u8
end

def foo(x : String.class)
  1_u16
end

def foo(x : Bool.class)
  1_u32
end

a = 1 || "foo" || true
foo(a.class)
