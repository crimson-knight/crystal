#!/usr/bin/env ruby
# frozen_string_literal: true

# Emit SMT-LIB for the Darwin descriptor flag change. The thread specs and
# the compiler handoff test check the OS calls and the actual handles.
def source(file)
  File.read(File.expand_path("../src/#{file}.cr", __dir__))
end

runtime = source("crystal/system/unix/pthread")
routine = runtime.split("def self.open_private_semaphore(", 2).fetch(1).split("{% end %}", 2).first
cursor = 0
['raise RuntimeError.from_os_error("sem_open", Errno::EINVAL) if sem_name.empty?',
 "with_semaphore_lock do", "LibC.sem_open(", 'raise RuntimeError.from_errno("sem_open") if handle == Pointer(LibC::SemT).new(-1.to_u64!)',
 "LibC.sem_unlink(sem_name)", "FileDescriptor.fcntl(fd, LibC::F_GETFD)",
 "FileDescriptor.fcntl(fd, LibC::F_SETFD,", "\n          handle\n",
 "rescue exception", "LibC.sem_close(handle)", "raise exception",
 "return yield unless current_thread?", "Crystal::System::Process.lock_read { yield }"].each do |event|
  pos = routine.index(event, cursor) or abort "Acquire, flag, publish or clean up: missing #{event}"
  cursor = pos + event.length
end

operation = routine.match(/FileDescriptor\.fcntl\(fd, LibC::F_SETFD, flags(?: ([|&^]) LibC::FD_CLOEXEC)?\)/)
abort "Unrecognized descriptor update" unless operation
operator = {"|" => "bvor", "&" => "bvand", "^" => "bvxor"}[operation[1]]
flags = %w[aarch64 x86_64].map do |cpu|
  source("lib_c/#{cpu}-darwin/c/fcntl").match(/^\s*FD_CLOEXEC\s*=\s*(\d+)$/)[1].to_i
end
abort "Check both Darwin targets" unless flags.uniq.size == 1 && flags.first.positive?
update = operator ? "(#{operator} prior mask)" : "prior"
puts <<~SMT
  (set-logic QF_BV)
  (declare-const prior (_ BitVec 32))
  (define-fun mask () (_ BitVec 32) (_ bv#{flags.first} 32))
  (define-fun after () (_ BitVec 32) #{update})
  (echo "A published wait handle closes on exec")
  (push)
  (assert (distinct (bvand after mask) mask))
  (check-sat)
  (pop)
  (echo "The update preserves every unrelated descriptor flag")
  (push)
  (assert (distinct (bvand after (bvnot mask)) (bvand prior (bvnot mask))))
  (check-sat)
  (pop)
  (exit)
SMT
