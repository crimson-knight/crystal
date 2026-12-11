module Crystal::InferReuse
  # The folder that holds the build server's socket, log and pid file:
  # `crystal-infer-<uid>` in the user's temporary folder (`TMPDIR`), or in
  # /tmp when `TMPDIR` is not a usable folder. It belongs to one user: it is
  # made with mode 0700, and the client and the server use it only when it is
  # a real folder of that user that no other user can open. The server's files
  # in it are mode 0600, and the client and the server only talk to processes
  # of their own user.
  module PrivateFolder
    NAME_PREFIX               = "crystal-infer-"
    FALLBACK_TEMPORARY_FOLDER = "/tmp"

    # The path of *socket_name* in the private folder of *uid* under
    # *temporary_folder*; under /tmp when *temporary_folder* is not an
    # absolute folder other than the root, or when the socket's path would be
    # longer than a Unix socket address holds
    # (`Socket::UNIXAddress::MAX_PATH_SIZE` bytes).
    def self.socket_path_in(temporary_folder : String, uid : LibC::UidT, socket_name : String) : String
      if usable_temporary_folder?(temporary_folder)
        path_in_temporary_folder = File.join(folder_in(temporary_folder, uid), socket_name)
        return path_in_temporary_folder if path_in_temporary_folder.bytesize <= Socket::UNIXAddress::MAX_PATH_SIZE
      end
      File.join(folder_in(FALLBACK_TEMPORARY_FOLDER, uid), socket_name)
    end

    # The private folder of *uid* in *temporary_folder*.
    def self.folder_in(temporary_folder : String, uid : LibC::UidT) : String
      File.join(temporary_folder, "#{NAME_PREFIX}#{uid}")
    end

    # Whether *temporary_folder* is an absolute path that names a folder
    # other than the root (`/`, `//` and `/./` all name the root).
    def self.usable_temporary_folder?(temporary_folder : String) : Bool
      return false unless temporary_folder.starts_with?('/')
      ::Path.posix(temporary_folder).normalize.to_s != "/"
    end

    # Makes *folder*, mode 0700, when it is missing, and returns why it is not
    # a private folder of *uid* (see `problem_with`), or `nil` when it is.
    def self.prepare(folder : String, uid : LibC::UidT) : String?
      begin
        Dir.mkdir(folder, 0o700)
      rescue File::AlreadyExistsError
        # An existing folder is checked like a new one.
      rescue error : File::Error
        return "it cannot be made (#{error.message})"
      end
      problem_with(File.info?(folder, follow_symlinks: false), uid)
    end

    # Why the file *folder_info* describes (read without following a symbolic link)
    # is not a private folder of *uid*, or `nil` when it is: a folder, not a
    # link to one, that belongs to *uid* and that no other user may read,
    # write or enter.
    def self.problem_with(folder_info : File::Info?, uid : LibC::UidT) : String?
      return "it is missing" unless folder_info
      return "it is a #{folder_info.type.to_s.downcase}, not a folder" unless folder_info.type.directory?
      return "it belongs to user #{folder_info.owner_id}" unless folder_info.owner_id == uid.to_s
      mode = folder_info.permissions.value
      return "other users have access to it (mode #{mode.to_s(8)})" unless mode & 0o077 == 0
      nil
    end

    # Creates *path* for writing with mode 0600, in place of any file there.
    # A symbolic link at *path* is removed, never written through, and the
    # file is created only when nothing took its place in between.
    def self.create_file(path : String, *, append : Bool = false) : IO::FileDescriptor
      File.delete?(path)
      flags = LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL | LibC::O_NOFOLLOW | LibC::O_CLOEXEC
      flags |= LibC::O_APPEND if append
      fd = LibC.open(path.check_no_null_byte, flags, 0o600)
      raise File::Error.from_errno("Unable to create the build server's file", file: path) if fd < 0
      IO::FileDescriptor.new(fd)
    end

    # Writes this process's id to the server's pid file for *socket_path*.
    def self.write_pid_file(socket_path : String) : Nil
      pid_file = create_file("#{socket_path}.pid")
      pid_file << ::Process.pid << '\n'
      pid_file.close
    end

    # The user id of the process at the other end of *socket*, or `nil` when
    # this platform cannot tell.
    def self.peer_uid(socket : UNIXSocket) : LibC::UidT?
      {% if flag?(:darwin) || flag?(:bsd) %}
        euid = uninitialized LibC::UidT
        egid = uninitialized LibC::GidT
        return nil unless LibC.getpeereid(socket.fd, pointerof(euid), pointerof(egid)) == 0
        euid
      {% elsif flag?(:linux) %}
        credentials = LibC::Ucred.new
        size = LibC::SocklenT.new(sizeof(LibC::Ucred))
        return nil unless LibC.getsockopt(socket.fd, LibC::SOL_SOCKET, LibC::SO_PEERCRED, pointerof(credentials).as(Void*), pointerof(size)) == 0
        credentials.uid
      {% else %}
        nil
      {% end %}
    end

    # Whether a peer of user id *peer_uid* (`nil`: unknown) runs as *uid*.
    def self.same_user?(peer_uid : LibC::UidT?, uid : LibC::UidT) : Bool
      peer_uid == uid
    end
  end
end
