require "json"
annotation Mark
end

@[Mark(1)]
private class Hidden
end

puts Hidden.new.class
