require "prelude"

a = 1

begin
  begin
    raise "OH NO"
  rescue
    raise "LALA"
  ensure
    a = 2
  end
rescue
end

a
