require "prelude"

a = 0
begin
  begin
    raise "Oh no!"
  ensure
    a = 1
  end
rescue
end

a
