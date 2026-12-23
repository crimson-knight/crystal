require "json"

@[Mark(1)]
private class Hidden
end

puts Hidden.new.class

annotation Mark
end
