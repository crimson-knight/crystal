require "prelude"

def capture(&block)
  block
end

coco = 1
capture do
  coco
end
coco
