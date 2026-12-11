def descend(depth : Int32) : Int32
  depth == -1 ? 0 : descend(depth + 1) + 1
end

begin
  puts descend(0)
rescue exception
  puts "rescued #{exception.class}"
end
