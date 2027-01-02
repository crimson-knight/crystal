# crystal: strict
require "../../../../spec_helper"
require "compiler/crystal/tools/watch/watcher"

# Record the real owner's calls without starting processes or installing a
# signal handler. A bounded script also catches a loop that missed its stop.
private class WatchBackend < Crystal::Watch::FileWatcher
  getter actions = [] of Symbol
  getter registrations = [] of Array(String)
  getter stop = Channel(Nil).new
  getter scenario : Symbol
  @reads = 0_u8

  def initialize(@scenario : Symbol)
  end

  @[Override]
  def watch(files : Set(String)) : Nil
    @actions << :register
    raise IO::Error.new("registration failed") if @scenario == :registration_error
    @registrations << files.to_a
    @stop.close if @scenario == :after_registration
  end

  @[Override]
  def wait_for_changes(debounce : Time::Span, stop : Channel(Nil)) : Array(String)
    stop.should be(@stop)
    @actions << :wait
    @reads += 1_u8
    raise IO::Error.new("unexpected repeated wait") if @reads > 2_u8
    raise IO::Error.new("read failed") if @scenario == :read_error
    if @reads == 1_u8 && @scenario.in?(:first_error, :later_error, :replace)
      return ["entry.cr"]
    end
    stop.close
    ["discarded.cr"]
  end

  @[Override]
  def close : Nil
    @actions << :close
  end
end

private class WatchOwner < Crystal::Watch::Watcher
  @attempt = 0_u8
  @active = false

  def initialize(@recorder : WatchBackend, *, run : Bool = true, empty : Bool = false)
    sources = [] of Crystal::Compiler::Source
    sources << Crystal::Compiler::Source.new("entry.cr", "1") unless empty
    super(Crystal::Compiler.new, sources, "entry", file_watcher: @recorder, run_mode: run)
  end

  @[Override]
  protected def setup_signal_handler : Nil
    @stop = @recorder.stop
    @stop.close if @recorder.scenario == :before_build
  end

  @[Override]
  protected def compile_files : Set(String)?
    @recorder.actions << :compile
    @attempt += 1_u8
    raise IO::Error.new("unexpected repeated build") if @attempt > 2_u8
    @stop.close if @recorder.scenario == :after_build
    return nil if @attempt == 1_u8 && @recorder.scenario == :first_error
    return nil if @attempt == 2_u8 && @recorder.scenario == :later_error
    Set{"entry.cr", "dep.cr"}
  end

  @[Override]
  protected def subscribed(count : UInt32) : Nil
    count.should eq(2_u32)
    @recorder.actions << :ready
  end

  @[Override]
  protected def spawn_run : Nil
    @active.should be_false
    @active = true
    @recorder.actions << :launch
    @stop.close if @recorder.scenario == :after_launch
  end

  @[Override]
  protected def kill_running_process : Nil
    return unless @active
    @recorder.actions << :reap
    @active = false
  end

  @[Override]
  protected def waiting : Nil
    @recorder.actions << :waiting
  end

  @[Override]
  protected def notify_changes(paths : Array(String)) : Nil
    paths.should eq(["entry.cr"])
    @recorder.actions << :changed
  end

  @[Override]
  protected def interrupted : Nil
    @recorder.actions << :notice
  end
end

describe Crystal::Watch::Watcher do
  describe "#run" do
    it "reaps the running child before rebuilding and the successor exactly once on stop" do
      backend = WatchBackend.new(:replace)
      WatchOwner.new(backend).run
      backend.actions.should eq([
        :compile, :register, :ready, :launch, :waiting, :wait, :reap, :changed,
        :compile, :register, :ready, :launch, :waiting, :wait, :reap, :close, :notice,
      ])
    end

    it "subscribes the entry on a failed first compile, then the entire successful set" do
      backend = WatchBackend.new(:first_error)
      WatchOwner.new(backend).run
      backend.registrations.should eq([["entry.cr"], ["entry.cr", "dep.cr"]])
      backend.actions.should eq([
        :compile, :register, :waiting, :wait, :changed,
        :compile, :register, :ready, :launch, :waiting, :wait, :reap, :close, :notice,
      ])
    end

    it "keeps the original registration on a later compile error and omits child work in compile-only mode" do
      backend = WatchBackend.new(:later_error)
      WatchOwner.new(backend, run: false).run
      backend.registrations.should eq([["entry.cr", "dep.cr"]])
      backend.actions.should eq([
        :compile, :register, :ready, :waiting, :wait, :changed,
        :compile, :waiting, :wait, :close, :notice,
      ])
    end

    context "at the boundary of each stop checkpoint" do
      it "never starts the next operation after a stop" do
        {
          :before_build       => [:close, :notice],
          :after_build        => [:compile, :close, :notice],
          :after_registration => [:compile, :register, :close, :notice],
          :after_launch       => [:compile, :register, :ready, :launch, :reap, :close, :notice],
          :during_wait        => [:compile, :register, :ready, :launch, :waiting, :wait, :reap, :close, :notice],
        }.each do |point, actions|
          backend = WatchBackend.new(point)
          WatchOwner.new(backend).run
          backend.actions.should eq(actions), Crystal::Watch::Transitions::OWNER
        end
      end
    end

    context "just past the boundary of a usable subscription" do
      it "refuses to enter an empty wait after the first compile error" do
        backend = WatchBackend.new(:first_error)
        expect_raises(Crystal::Error, "Watch failed: no files to watch") do
          WatchOwner.new(backend, empty: true).run
        end
        backend.actions.should eq([:compile, :close])
      end

      it "reports a rejected subscription before announcing or launching" do
        backend = WatchBackend.new(:registration_error)
        expect_raises(Crystal::Error, "Watch failed: registration failed") { WatchOwner.new(backend).run }
        backend.actions.should eq([:compile, :register, :close])
      end

      it "reaps the child and closes on a read error without announcing a signal" do
        backend = WatchBackend.new(:read_error)
        expect_raises(Crystal::Error, "Watch failed: read failed") { WatchOwner.new(backend).run }
        backend.actions.should eq([:compile, :register, :ready, :launch, :waiting, :wait, :reap, :close])
      end
    end
  end
end
