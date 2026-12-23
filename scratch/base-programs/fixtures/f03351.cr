require "prelude"

def foo(exe)
  begin
    raise Exception.new("foo") if 1 == 1
    exe
  rescue exe
    exe
  end
end

ex = foo(1).as(Exception)
ex.message.not_nil!
