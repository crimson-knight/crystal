require "json"
annotation Mark
end

macro mark_it(name)
  @[Mark(1)]
  @[JSON::Field(key: "renamed")]
  value = 1
end

class Row
  def mark_it(name)
    name + 1
  end
end

def run_with(&)
  with Row.new yield
end

run_with do
  puts typeof(mark_it(1))
end
