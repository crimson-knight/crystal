{% if flag?(:alloc_sample) %}
  module Crystal
    # Probe only (built with `-Dalloc_sample`): byte-weighted sampling of the
    # compiler's own allocations. With `CRYSTAL_ALLOC_SAMPLE=PATH`, every
    # `INTERVAL_BYTES` allocated through `GC.malloc`, `GC.malloc_atomic` and
    # `GC.realloc` records the call stack's return addresses, unslid, into a
    # buffer outside the collected heap. At exit the buffer is written to PATH
    # as one line per sample: `stage bytes address address ...`; `atos`
    # symbolizes the addresses offline.
    module AllocSample
      INTERVAL_BYTES = 262_144_i64
      FRAMES         =          24
      CAPACITY       =   2_000_000

      @@active = false
      @@busy = false
      @@countdown = INTERVAL_BYTES
      @@buffer = Pointer(UInt64).null
      @@count = 0
      @@stage = 0_u64
      @@stage_names = [] of String
      @@slide = 0_u64
      @@path = ""
      @@frames = Pointer(UInt64).null
      @@depth = 0

      def self.start(path : String) : Nil
        @@path = path
        @@buffer = LibC.malloc(CAPACITY.to_u64 * (FRAMES + 3) * 8).as(UInt64*)
        @@frames = LibC.malloc(FRAMES.to_u64 * 8).as(UInt64*)
        @@slide = LibC._dyld_get_image_vmaddr_slide(0).to_u64!
        @@stage_names << "start"
        @@active = true
        at_exit { write }
      end

      def self.stage_finished(name : String) : Nil
        return unless @@active
        @@busy = true
        @@stage_names << name
        @@stage = (@@stage_names.size - 1).to_u64
        # Object emission runs on several threads; the probe covers the
        # one-thread front end only.
        @@active = false if name == "Codegen (crystal)"
        @@busy = false
      end

      @[AlwaysInline]
      def self.allocated(size : LibC::SizeT) : Nil
        return unless @@active
        return if @@busy
        @@countdown -= size.to_i64
        return if @@countdown > 0
        weight = 0_i64
        while @@countdown <= 0
          @@countdown += INTERVAL_BYTES
          weight += INTERVAL_BYTES
        end
        weight = size.to_i64 if size.to_i64 > weight
        record(weight)
      end

      def self.record(weight : Int64) : Nil
        return if @@count >= CAPACITY
        @@busy = true
        @@depth = 0
        callback = ->(context : LibUnwind::Context, data : Void*) do
          depth = Crystal::AllocSample.depth
          return LibUnwind::ReasonCode::END_OF_STACK if depth >= Crystal::AllocSample::FRAMES
          {% if flag?(:arm) %}
            ip = __crystal_unwind_get_ip(context).to_u64!
          {% else %}
            ip = LibUnwind.get_ip(context).to_u64!
          {% end %}
          Crystal::AllocSample.push_frame(ip)
          LibUnwind::ReasonCode::NO_REASON
        end
        LibUnwind.backtrace(callback, Pointer(Void).null)
        slot = @@buffer + @@count.to_u64 * (FRAMES + 3)
        slot[0] = @@stage
        slot[1] = weight.to_u64
        slot[2] = @@depth.to_u64
        FRAMES.times { |index| slot[3 + index] = index < @@depth ? @@frames[index] &- @@slide : 0_u64 }
        @@count += 1
        @@busy = false
      end

      def self.depth : Int32
        @@depth
      end

      def self.push_frame(ip : UInt64) : Nil
        @@frames[@@depth] = ip
        @@depth += 1
      end

      def self.write : Nil
        @@active = false
        File.open(@@path, "w") do |file|
          @@stage_names.each_with_index { |name, index| file.puts "# stage #{index} #{name}" }
          @@count.times do |sample_index|
            slot = @@buffer + sample_index.to_u64 * (FRAMES + 3)
            file << slot[0] << ' ' << slot[1]
            slot[2].times { |index| file << " 0x" << slot[3 + index].to_s(16) }
            file << '\n'
          end
        end
      end
    end
  end
{% end %}
