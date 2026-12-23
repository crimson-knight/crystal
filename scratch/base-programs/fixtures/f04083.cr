class Counter
  def steps
    first = ->(number : Int32) { number &+ 1 }
    second = ->(number : Int32) { number &+ 2 }
    label = ->{ 3 }
    first.call(1) &+ second.call(1) &+ label.call
  end
end

Counter.new.steps
