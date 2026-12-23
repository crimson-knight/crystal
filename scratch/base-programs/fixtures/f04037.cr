abstract struct Entry
end

struct FooEntry < Entry
  def initialize
    @uid = ""
  end
end

struct BarEntry < Entry
  def initialize
    @uid = ""
  end
end

sizeof(Entry)
