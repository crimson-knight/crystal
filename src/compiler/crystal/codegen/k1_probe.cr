module Crystal
  # Card K1 probe only (never shipped): seconds spent in each checkpoint
  # step of a build, printed to STDERR at exit when `CRYSTAL_K1_PROBE=1`.
  module K1Probe
    ENABLED = ENV["CRYSTAL_K1_PROBE"]? == "1"
    @@seconds = Hash(String, Float64).new(0.0)
    @@counts = Hash(String, Int32).new(0)
    @@maxima = Hash(String, Float64).new(0.0)
    @@lock = Sync::Mutex.new
    @@registered = false

    def self.time(label : String, &)
      return yield unless ENABLED
      started_at = Time.instant
      begin
        yield
      ensure
        add(label, (Time.instant - started_at).total_seconds)
      end
    end

    def self.add(label : String, seconds : Float64) : Nil
      return unless ENABLED
      @@lock.synchronize do
        unless @@registered
          @@registered = true
          at_exit { K1Probe.report }
        end
        @@seconds[label] += seconds
        @@counts[label] += 1
        @@maxima[label] = seconds if seconds > @@maxima[label]
      end
    end

    def self.report : Nil
      @@seconds.each do |label, seconds|
        STDERR.puts "K1PROBE #{label} total=#{seconds.round(4)} count=#{@@counts[label]} max=#{@@maxima[label].round(4)}"
      end
    end
  end
end
