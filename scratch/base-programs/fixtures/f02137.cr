private struct Test
  def initialize(@test : Test?)
  end
end

Test.new(Test.new(nil))
