abstract struct Base
end

struct Refused < Base
  def initialize(@x : Int32)
  end
end
