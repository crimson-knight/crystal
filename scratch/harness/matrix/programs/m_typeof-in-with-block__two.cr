require "json"
annotation Mark
end

class Row
  def size
    2
  end
end

def run_with(&)
  with Row.new yield
end

run_with do
  value = 1.as(typeof(begin
    @[Mark(1)]
    @[JSON::Field(key: "renamed")]
    x = size
    x
  end))
  puts value
end
