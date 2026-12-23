class My
  @name : String
  @caps : String

  def initialize(@name, @caps = self.name)
  end

  def name
    @name
  end
end

My.new("foo")
