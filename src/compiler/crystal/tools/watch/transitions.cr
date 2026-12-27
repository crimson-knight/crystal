# crystal: strict

module Crystal::Watch
  # Value decisions used by every backend and by the session owner.
  # These decisions have no side effects or dependency on a kernel queue.
  module Transitions
    enum Backend : UInt8
      Native
      Polling
      Closed
    end

    enum Registration : UInt8
      Installed
      Fallback
      Close
    end

    enum Batch : UInt8
      Wait
      Debounce
      Deliver
      Stop
    end

    enum Step : UInt8
      Start
      Compile
      Register
      Launch
      Wait
      Changed
      Stop
    end

    COVERAGE = "A missing native watch moves the whole set to polling until close"
    CLOSED   = "A closed backend stays closed"
    CONTENT  = "An observation reports every changed path once in request order"
    CANCEL   = "Stop discards a pending batch before delivery"
    DEBOUNCE = "An observed change gets at most one debounce before delivery"
    OWNER    = "Stop wins at every boundary before the next owner action"
    RETRY    = "The first failed build subscribes its sources before waiting"
    LAUNCH   = "Only a successful registered build can start the requested child"
    REBUILD  = "Only a delivered change replaces a running program"

    # Chooses the destination of a completed registration. A failed
    # preparation never commits the proposed destination.
    def self.backend(current : Backend, event : Registration) : Backend
      return Backend::Closed if current.closed? || event.close?
      return Backend::Polling if current.polling? || event.fallback?
      Backend::Native
    end

    # Determines whether the next read can wait or must drain an event.
    def self.batch(stopped : Bool, changed : Bool, debounce : Bool) : Batch
      return Batch::Stop if stopped
      return Batch::Wait unless changed
      debounce ? Batch::Debounce : Batch::Deliver
    end

    # Compares two complete scans. Nil means the requested file was absent.
    def self.changes(previous : Hash(String, Bytes?), current : Hash(String, Bytes?)) : Array(String)
      changed = [] of String
      current.each do |path, digest|
        changed << path unless previous.has_key?(path) && previous[path]? == digest
      end
      previous.each_key { |path| changed << path unless current.has_key?(path) }
      changed
    end

    # Chooses the owner's next action after the preceding one has completed.
    def self.advance(after : Step, stopped : Bool, built : Bool, subscribed : Bool, run : Bool, changed : Bool) : Step
      return Step::Stop if stopped
      case after
      in .start?, .changed?
        Step::Compile
      in .compile?
        built || !subscribed ? Step::Register : Step::Wait
      in .register?
        built && run ? Step::Launch : Step::Wait
      in .launch?
        Step::Wait
      in .wait?
        changed ? Step::Changed : Step::Wait
      in .stop?
        Step::Stop
      end
    end
  end
end
