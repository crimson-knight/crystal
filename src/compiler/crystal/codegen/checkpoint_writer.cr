{% unless flag?(:without_mt) %}
  require "wait_group"
{% end %}

module Crystal
  # Writes the cache files that serve only a later build of the same
  # program (the unit's bitcode file, its hash record, the records of its
  # release partitions) off the critical path of the build that makes them.
  #
  # The writes run one after the other, in the order they were queued, on a
  # fiber of their own, while the build goes on with optimizing, emitting and
  # linking. The build waits for them (`#finish`) before it lets go of the
  # cache directory's lock, so the files are the ones an inline writer leaves,
  # in the same order. An inline writer (`Compiler#checkpoints_inline?`, and
  # every writer of a compiler built without threads) runs each write at once.
  class CheckpointWriter
    @list_of_pending_writes = Deque(Proc(Nil)).new
    @is_draining = false
    @first_failure : Exception?
    {% unless flag?(:without_mt) %}
      @lock = Sync::Mutex.new
      @everything_written = WaitGroup.new
    {% end %}

    def initialize(*, @inline : Bool)
    end

    # Whether each write runs at once, in the order of the build.
    def inline? : Bool
      {% if flag?(:without_mt) %}
        true
      {% else %}
        @inline
      {% end %}
    end

    # Runs *write* now when the writer is inline; otherwise queues it behind
    # the writes queued before it.
    def write(&write : -> Nil) : Nil
      return write.call if inline?

      {% unless flag?(:without_mt) %}
        @everything_written.add(1)
        must_start_draining = @lock.synchronize do
          @list_of_pending_writes.push(write)
          is_idle = !@is_draining
          @is_draining = true
          is_idle
        end
        spawn(name: "checkpoint writer") { drain } if must_start_draining
      {% end %}
    end

    # Waits for every queued write, then raises the failure of the first one
    # that failed, as an inline write would have.
    def finish : Nil
      wait_for_pending_writes
      if failure = @first_failure
        raise failure
      end
    end

    # Waits for every queued write after the build failed: the build's own
    # failure is the one it reports.
    def finish_after_failure : Nil
      wait_for_pending_writes
    end

    private def wait_for_pending_writes : Nil
      {% unless flag?(:without_mt) %}
        @everything_written.wait
      {% end %}
    end

    {% unless flag?(:without_mt) %}
      # Runs the queued writes. After a failure the later ones are skipped,
      # as an inline write's failure stops the build before them.
      private def drain : Nil
        while write = next_pending_write?
          begin
            write.call unless @first_failure
          rescue ex
            @lock.synchronize { @first_failure ||= ex }
          ensure
            @everything_written.done
          end
        end
      end

      private def next_pending_write? : Proc(Nil)?
        @lock.synchronize do
          write = @list_of_pending_writes.shift?
          @is_draining = false unless write
          write
        end
      end
    {% end %}
  end
end
