# crystal: strict
{% skip_file unless flag?(:darwin) %}

# The test already owns a child or has the build server's reported PID.
# Read just its descriptors. A list of all system PIDs may be unavailable.
module DarwinDescriptorSnapshot
  # libproc.h and sys/proc_info.h on Darwin arm64 and x86_64.
  lib Native
    struct Descriptor
      number : Int32
      kind : UInt32
    end

    # psem_fdinfo contains proc_fileinfo, vinfo_stat, then psem_name.
    struct Semaphore
      open_flags : UInt32
      status : UInt32
      offset : Int64
      kind : Int32
      guard_flags : UInt32
      stat : UInt64[17]
      name : UInt8[1024]
    end

    # proc_vnodepathinfo contains two vnode_info_path values. Each starts
    # with vnode_info (vinfo_stat plus the type, padding and filesystem ID).
    struct Paths
      current_info : UInt64[19]
      current : UInt8[1024]
      root_info : UInt64[19]
      root : UInt8[1024]
    end

    fun proc_pidinfo(pid : Int32, flavor : Int32, argument : UInt64, buffer : Void*, bytes : Int32) : Int32
    fun proc_pidfdinfo(pid : Int32, fd : Int32, flavor : Int32, buffer : Void*, bytes : Int32) : Int32
  end

  PROC_PIDLISTFDS       =       1
  PROC_PIDVNODEPATHINFO =       9
  PROC_PIDFDPSEMINFO    =       4
  PROC_FP_CLEXEC        =   2_u32
  PROX_FDTYPE_PSEM      =   4_u32
  PROX_FDTYPE_PIPE      =   6_u32
  LIMIT                 = 256_u16

  record Handle, descriptor : UInt32, name : String

  # The signed pid_t at the C boundary has no useful zero or negative case.
  def self.process_id(pid : UInt32) : Int32
    raise ArgumentError.new("expected a positive Darwin PID") unless pid.in?(1_u32..Int32::MAX.to_u32)
    pid.to_i32
  end

  # A stale PID cannot authorize a signal to an unrelated process.
  def self.owns_directory?(pid : UInt32, directory : String) : Bool
    paths = Native::Paths.new
    bytes = Native.proc_pidinfo(process_id(pid), PROC_PIDVNODEPATHINFO, 0_u64, pointerof(paths), sizeof(Native::Paths))
    return false unless bytes == sizeof(Native::Paths)
    path = paths.current
    length = path.index(0_u8) || return false
    String.new(path.to_unsafe, length) == File.realpath(directory)
  end

  def self.read(pid : UInt32) : Hash(UInt32, UInt32)
    # The extra slot distinguishes a full test inventory from truncation.
    entries = Slice(Native::Descriptor).new(LIMIT + 1_u16, Native::Descriptor.new)
    bytes = Native.proc_pidinfo(process_id(pid), PROC_PIDLISTFDS, 0_u64, entries.to_unsafe, entries.bytesize)
    raise RuntimeError.from_errno("proc_pidinfo(PROC_PIDLISTFDS) for #{pid}") unless bytes.positive?
    decode(entries, bytes)
  end

  def self.decode(entries : Slice(Native::Descriptor), bytes : Int32) : Hash(UInt32, UInt32)
    width = sizeof(Native::Descriptor)
    unless bytes.positive? && bytes % width == 0 && bytes <= entries.bytesize
      raise ArgumentError.new("missing or partial Darwin descriptor list")
    end
    count = bytes // width
    raise ArgumentError.new("more than 256 Darwin descriptors") if count > LIMIT
    by_number = Hash(UInt32, UInt32).new
    count.times do |index|
      entry = entries[index]
      raise ArgumentError.new("negative Darwin descriptor") if entry.number.negative?
      number = entry.number.to_u32
      raise ArgumentError.new("duplicate Darwin descriptor #{number}") if by_number.has_key?(number)
      by_number[number] = entry.kind
    end
    by_number
  end

  def self.handle(fd : UInt32, semaphore : Native::Semaphore, bytes : Int32) : Handle
    unless bytes == sizeof(Native::Semaphore)
      raise ArgumentError.new("incomplete semaphore record at descriptor #{fd}")
    end
    unless semaphore.status.bits_set?(PROC_FP_CLEXEC)
      raise ArgumentError.new("semaphore #{fd} is missing close-on-exec")
    end
    buffer = semaphore.name
    length = buffer.index(0_u8) || raise ArgumentError.new("unterminated semaphore name at descriptor #{fd}")
    name = String.new(buffer.to_unsafe, length)
    unless name.matches?(/\A\/CRYSTAL\/[1-9][0-9]*\z/) && name.lchop("/CRYSTAL/").to_u64?
      raise ArgumentError.new("invalid wait handle name at descriptor #{fd}")
    end
    Handle.new(fd, name)
  end

  # Preserve two distinct descriptors created by the same thread.
  def self.wait_handles(pid : UInt32) : Array(Handle)
    list_of_handles = [] of Handle
    read(pid).each do |number, kind|
      next unless kind == PROX_FDTYPE_PSEM
      semaphore = Native::Semaphore.new
      bytes = Native.proc_pidfdinfo(process_id(pid), number.to_i32, PROC_PIDFDPSEMINFO, pointerof(semaphore), sizeof(Native::Semaphore))
      raise RuntimeError.from_errno("proc_pidfdinfo for #{pid}, descriptor #{number}") unless bytes.positive?
      list_of_handles << handle(number, semaphore, bytes)
    end
    checked_handles(list_of_handles)
  end

  # The main thread opens two handles. The monitor can open one more
  # from a second thread while a syscall blocks the scheduler.
  def self.checked_handles(handles : Array(Handle)) : Array(Handle)
    count = handles.size
    raise ArgumentError.new("missing wait handles: #{handles}") if count < 2_u8
    raise ArgumentError.new("too many wait handles: #{handles}") if count > 3_u8
    raise ArgumentError.new("duplicate wait descriptor") unless handles.map(&.descriptor).uniq!.size == count
    creators = handles.map(&.name).uniq!.size
    unless creators == (count == 2_u8 ? 1_u8 : 2_u8)
      raise ArgumentError.new("wrong wait handle creators: #{handles}")
    end
    handles.sort_by(&.descriptor)
  end
end
