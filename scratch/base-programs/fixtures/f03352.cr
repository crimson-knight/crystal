require "prelude"

def foo(exe)
  begin
    raise Exception.new("foo") if 1 == 2
    exe
  rescue exe
    exe
  end
end

foo(10).as(Int32)
