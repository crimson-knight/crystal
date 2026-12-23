require "json"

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
    x = size
    x
  end))
  puts value
end

annotation Mark
end
