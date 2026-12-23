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
    @[Deprecated("use other")]
    x = size
    x
  end))
  puts value
end
