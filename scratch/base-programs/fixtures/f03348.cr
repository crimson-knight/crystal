require "prelude"

while true
  begin
    raise "foo"
  rescue ex
    break
  end
end

ex.not_nil!.message.to_s
