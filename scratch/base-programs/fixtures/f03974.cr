require "prelude"

class Shelf(T)
  getter list_of_items = [] of T
end

class WideShelf(T) < Shelf(T)
  @padding = 0_i64
end

shelf_buffer = uninitialized ReferenceStorage(Shelf(Int32))
shelf = Shelf(Int32).unsafe_construct(pointerof(shelf_buffer))
shelf.list_of_items << 42
shelf.is_a?(WideShelf(Int32)) ? 0 : shelf.list_of_items.first
