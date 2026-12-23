require "json"
annotation Mark
end

@[NoSuchName]
private class Hidden
end

puts Hidden.new.class
