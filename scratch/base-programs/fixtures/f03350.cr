require "prelude"

def foo(exe)
  begin
    raise exe
  rescue exe
    exe
  end
end

ex = Exception.new("foo")
ex = foo(ex)
ex.message.not_nil!
