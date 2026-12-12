# crystal: strict

class Channel(T)
  # Closes the channel.
  # The method prevents any new value from being sent to the channel.
  #
  # If the channel has buffered values, then subsequent calls to `#receive` and `#receive?` will
  # succeed and consume the buffer until it is empty.
  #
  # All fibers blocked in `send` or `receive` will be awakened with `Channel::ClosedError`.
  # All subsequent calls to `#send` will consider the channel closed.
  # Subsequent calls to `#receive` and `#receive?` will consider the channel closed once the
  # buffer is empty.
  #
  # Calling `#close` on a closed channel does not have any effect.
  #
  # It returns `true` when the channel was successfully closed, or `false` if it was already closed.
  def close : Bool
    sender_list = Crystal::PointerLinkedList(Sender(T)).new
    receiver_list = Crystal::PointerLinkedList(Receiver(T)).new

    @lock.sync do
      return false if @closed
      @closed = true

      @senders, sender_list = sender_list, @senders
      @receivers, receiver_list = receiver_list, @receivers
    end

    sender_list.each(&.value.close)
    receiver_list.each(&.value.close)
    true
  end

  # Returns `true` if this channel has been closed for new submissions.
  #
  # NOTE: A closed buffered channel continues to deliver remaining buffered values
  # through `#receive` and `#receive?` until the internal buffer is drained.
  def closed? : Bool
    @closed
  end

  # Sends a value to the channel.
  # If the channel has spare capacity, then the method returns immediately.
  # Otherwise, this method blocks the calling fiber until another fiber calls `#receive` on the channel.
  #
  # Raises `ClosedError` if the channel is closed or closes while waiting on a full channel.
  def send(value : T) : self
    sender = Sender(T).new

    @lock.lock

    case send_internal(value)
    in .delivered?
      @lock.unlock
    in .closed?
      @lock.unlock
      raise ClosedError.new
    in .none?
      sender.fiber = Fiber.current
      sender.data = value
      @senders.push pointerof(sender)
      @lock.unlock

      Fiber.suspend

      case sender.state
      in .delivered?
        # ignore
      in .closed?
        raise ClosedError.new
      in .none?
        raise "BUG: Fiber was awaken without channel delivery state set"
      end
    end

    self
  end

  protected def send_internal(value : T) : DeliveryState
    if @closed
      DeliveryState::Closed
    elsif receiver_ptr = dequeue_receiver
      receiver_ptr.value.data = value
      receiver_ptr.value.state = DeliveryState::Delivered
      receiver_ptr.value.fiber.enqueue

      DeliveryState::Delivered
    elsif (queue = @queue) && queue.size < @capacity
      queue << value

      DeliveryState::Delivered
    else
      DeliveryState::None
    end
  end

  # Receives a value from the channel.
  #
  # If there is a value waiting, then it is returned immediately. Otherwise, this method blocks until a value is sent to the channel.
  #
  # For buffered channels, remaining values in the buffer are delivered first even if the channel is closed.
  #
  # Raises `ClosedError` if the channel is closed (with no buffered values remaining) or closes while waiting for receive.
  #
  # ```
  # channel = Channel(Int32).new
  # spawn do
  #   channel.send(1)
  # end
  # channel.receive # => 1
  # ```
  def receive : T
    receive_impl { raise ClosedError.new }
  end

  # Receives a value from the channel.
  #
  # If there is a value waiting, it is returned immediately. Otherwise, this method blocks until a value is sent to the channel.
  #
  # For buffered channels, remaining values in the buffer are delivered first even if the channel is closed.
  #
  # Returns `nil` if the channel is closed (with no buffered values remaining) or closes while waiting for receive.
  def receive? : T?
    receive_impl { return nil }
  end

  private def dequeue_receiver : Pointer(Receiver(T))?
    while receiver_ptr = @receivers.shift?
      select_context = receiver_ptr.value.select_context
      if select_context && !select_context.try_trigger
        receiver_ptr.value.state = DeliveryState::Delivered
        next
      end

      break
    end

    receiver_ptr
  end

  private def dequeue_sender : Pointer(Sender(T))?
    while sender_ptr = @senders.shift?
      select_context = sender_ptr.value.select_context
      if select_context && !select_context.try_trigger
        sender_ptr.value.state = DeliveryState::Delivered
        next
      end

      break
    end

    sender_ptr
  end

  @[Override]
  def next : T | Stop
    receive_impl { stop }
  end

  # :nodoc:
  def send_select_action(value : T) : SendAction(T)
    SendAction.new(self, value)
  end

  # :nodoc:
  def receive_select_action : StrictReceiveAction(T)
    StrictReceiveAction.new(self)
  end

  # :nodoc:
  def receive_select_action? : LooseReceiveAction(T)
    LooseReceiveAction.new(self)
  end
end
