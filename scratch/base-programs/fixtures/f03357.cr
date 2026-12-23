require "prelude"

def invoke(&block)
  block.call
end

ex = nil

invoke do
  begin
  rescue ex
  end
end
