require "json"
annotation Mark
end

@[Deprecated("use other")]
private class Hidden
end

puts Hidden.new.class
