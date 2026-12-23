macro foo(x)       #  1
  @{{x}}           #  2
                   #  3
  def bar          #  4
  end              #  5
end                #  6
                   #  7
class Foo          #  8
  foo(x = 1)       #  9
end
