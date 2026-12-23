require "prelude"

class MyEx < Exception
end

begin
  raise MyEx.new
rescue MyEx
  1
end
