abstract struct Entry
  def initialize(@uid : String, @country : String)
  end

  def uid
    @uid
  end
end

struct MyEntry < Entry
end

entry = MyEntry.new("1", "GER")
entry.as(Entry).uid
