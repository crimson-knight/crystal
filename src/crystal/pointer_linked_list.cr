# :nodoc:
#
# Doubly linked list of `T` structs referenced as pointers.
# `T` that must include `Crystal::PointerLinkedList::Node`.
struct Crystal::PointerLinkedList(T)
  @head : Pointer(T) = Pointer(T).null

  module Node
    macro included
      property previous : ::Pointer(self) = ::Pointer(self).null
      property next : ::Pointer(self) = ::Pointer(self).null
    end
  end

  # Removes and returns head from the list, yields if empty
  def shift(&)
    if empty?
      yield
    else
      @head.tap { |t| delete(t) }
    end
  end

  # Removes and returns tail from the list, yields if empty.
  def pop(&)
    if !empty?
      h = @head
      t = (h.value.previous || h).tap { |t| delete(t) }
    else
      yield
    end
  end

  # Iterates the list.
  def each(&) : Nil
    node = @head
    while node
      _next = node.value.next
      _next = Pointer(T).null if _next == @head
      yield node
      node = _next
    end
  end

  # Iterates the list before clearing it.
  def consume_each(&) : Nil
    each { |node| yield node }
    @head = Pointer(T).null
  end
end

require "./pointer_linked_list/links"
