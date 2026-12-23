require "prelude"

begin
  raise "OH NO"
rescue ex
end
ex.not_nil!.message
