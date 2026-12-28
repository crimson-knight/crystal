# crystal: strict
require "wait_group"

module Crystal
  class Compiler
    # :nodoc:
    # Shares one failure between the bitcode producer and its object workers.
    # Closing the input wakes a producer blocked behind a full buffer. A
    # worker can still fail after the last send, so always join before
    # returning the result to the caller that holds the build lock.
    private class ObjectQueue
      @workers = WaitGroup.new
      @guard = Sync::Mutex.new
      @propagate : Proc(NoReturn)?

      # Buffer at most two units per worker and never more than this batch.
      # Widen before doubling so even the largest worker count can be clamped.
      def self.channel_capacity(worker_count : UInt32, unit_count : UInt32) : UInt32
        Math.min(worker_count.to_u64 * 2_u64, unit_count.to_u64).to_u32
      end

      # Creates a queue for a single batch of object files.
      def initialize(@input : Channel(CompilationUnit))
      end

      # Runs the producer and rethrows the first error on the calling fiber.
      def run(&produce : ObjectQueue -> Nil) : Nil
        begin
          produce.call(self)
        rescue ex
          stop { raise ex }
        ensure
          @input.close
          @workers.wait
          if propagate = @guard.synchronize { @propagate }
            propagate.call
          end
        end
      end

      # Only the producer prepares units. A worker failure stops preparation
      # of the next unit. A concurrent close can still wake a blocked send.
      def produce(units : Iterator(CompilationUnit), &prepare : CompilationUnit -> Nil) : Nil
        units.each do |unit|
          break if failed?
          prepare.call(unit)
          @input.send(unit)
        end
      end

      # Starts a worker that drains a normal close and drops pending work
      # after a failure. A unit already in progress can finish.
      def start(&compile : CompilationUnit -> Nil) : Nil
        @workers.spawn do
          while unit = @input.receive?
            break if failed?
            compile.call(unit)
          end
        rescue ex
          stop { raise ex }
        end
      end

      # Returns whether this build has already failed.
      def failed? : Bool
        @guard.synchronize { !@propagate.nil? }
      end

      # Records the original error before closing the channel. The blocked
      # producer may see Channel::ClosedError as a result of this close.
      private def stop(&propagate : -> NoReturn) : Nil
        @guard.synchronize { @propagate ||= propagate }
        @input.close
      end
    end
  end
end
