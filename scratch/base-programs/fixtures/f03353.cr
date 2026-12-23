require "prelude"

begin
  print 1
  raise "OH NO"
  print 0
rescue
  print 2
ensure
  print 3
  exit
  print 4
end
print 5
