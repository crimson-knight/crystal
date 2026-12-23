macro foo
end

ITS = {} of String => String

macro coco
  {% ITS["foo"] = yield %}
  1
end

coco do
  foo
end
