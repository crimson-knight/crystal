# crystal: strict

struct Crystal::PointerLinkedList(T)
  @[AlwaysInline]
  protected def self.link(p : Pointer(T), q : Pointer(T)) : Nil
    p.value.next = q
    q.value.previous = p
  end

  @[AlwaysInline]
  protected def self.insert_impl(new : Pointer(T), prev : Pointer(T), _next : Pointer(T)) : Nil
    prev.value.next = new
    new.value.previous = prev
    new.value.next = _next
    _next.value.previous = new
  end

  def first? : Pointer(T)?
    if node = @head
      node
    end
  end

  # Returns `true` if the list is empty, otherwise false.
  def empty? : Bool
    @head.null?
  end

  # Prepends *node* to the head of the list.
  def unshift(node : Pointer(T)) : Nil
    if !empty?
      typeof(self).insert_impl node, @head.value.previous, @head
    else
      node.value.previous = node
      node.value.next = node
    end
    @head = node
  end

  # Appends *node* to the tail of the list.
  def push(node : Pointer(T)) : Nil
    if empty?
      node.value.previous = node
      node.value.next = node
      @head = node
    else
      typeof(self).insert_impl node, @head.value.previous, @head
    end
  end

  # Removes *node* from the list.
  def delete(node : Pointer(T)) : Nil
    _next = node.value.next

    if node != _next
      @head = _next if @head == node
      typeof(self).link node.value.previous, _next
    else
      @head = Pointer(T).null
    end

    node.value.next = Pointer(T).null
    node.value.previous = Pointer(T).null
  end

  # Returns and returns head from the list, `nil` if empty.
  def shift? : Pointer(T)?
    shift { nil }
  end

  # Removes and returns tail from the list, `nil` if empty.
  def pop? : Pointer(T)?
    pop { nil }
  end
end
