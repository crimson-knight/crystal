class Animal
  def self.tag
    0
  end
end

class Dog < Animal
  def self.tag
    1
  end
end

class Bird < Animal
  def self.tag
    2
  end
end

class Box(T) < Animal
  def initialize(@value : T)
  end

  def self.tag
    4
  end
end

abstract struct Shape
  def self.tag
    0
  end
end

struct Rect < Shape
  def self.tag
    5
  end
end

struct Circle < Shape
  def self.tag
    6
  end
end

module LateMod
  def self.tag
    7
  end
end

class LateImpl < Animal
  include LateMod

  def self.tag
    8
  end
end
