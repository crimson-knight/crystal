require "../../spec_helper"
require "../../support/env"

# The build server is a Unix-only feature (it forks).
{% skip_file unless flag?(:unix) %}

private SOCKET_NAME = "0123456789abcdef0123.sock"

private def own_uid : LibC::UidT
  LibC.getuid
end

private def private_folder_name : String
  "crystal-infer-#{own_uid}"
end

# Yields a new, empty scratch folder with a short path, so that socket paths
# in it fit in a Unix socket address, and removes it afterwards.
private def with_scratch_folder(&)
  folder = File.join(Dir.tempdir, "cr-pf-#{Random::Secure.hex(4)}")
  Dir.mkdir(folder, 0o700)
  begin
    yield folder
  ensure
    FileUtils.rm_rf(folder)
  end
end

private def mode_of(path : String) : Int16
  File.info(path, follow_symlinks: false).permissions.value & 0o777
end

describe "Crystal::InferReuse::PrivateFolder.socket_path_in" do
  limit = Socket::UNIXAddress::MAX_PATH_SIZE

  it "puts the socket in the user's own folder in the temporary folder" do
    Crystal::InferReuse::PrivateFolder.socket_path_in("/var/folders/ab/cd/T", own_uid, SOCKET_NAME)
      .should eq("/var/folders/ab/cd/T/#{private_folder_name}/#{SOCKET_NAME}")
  end

  it "keeps the temporary folder when the socket path is exactly as long as a socket address holds" do
    folder = "/" + "a" * (limit - private_folder_name.bytesize - SOCKET_NAME.bytesize - 3)
    path = Crystal::InferReuse::PrivateFolder.socket_path_in(folder, own_uid, SOCKET_NAME)
    path.should eq("#{folder}/#{private_folder_name}/#{SOCKET_NAME}")
    path.bytesize.should eq(limit)
  end

  it "uses the user's own folder in /tmp when the socket path is one byte longer than a socket address holds" do
    folder = "/" + "a" * (limit - private_folder_name.bytesize - SOCKET_NAME.bytesize - 2)
    "#{folder}/#{private_folder_name}/#{SOCKET_NAME}".bytesize.should eq(limit + 1)
    Crystal::InferReuse::PrivateFolder.socket_path_in(folder, own_uid, SOCKET_NAME)
      .should eq("/tmp/#{private_folder_name}/#{SOCKET_NAME}")
  end

  {"", "tmp", "./tmp", "/", "//", "/./", "/a/.."}.each do |temporary_folder|
    it "uses the user's own folder in /tmp for the temporary folder #{temporary_folder.inspect}" do
      Crystal::InferReuse::PrivateFolder.socket_path_in(temporary_folder, own_uid, SOCKET_NAME)
        .should eq("/tmp/#{private_folder_name}/#{SOCKET_NAME}")
    end
  end
end

describe "Crystal::InferReuse.socket_path" do
  it "puts the socket in the user's own folder in TMPDIR" do
    with_env("TMPDIR": "/private/var/folders/xy/T/") do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr))
        .should match(%r{\A/private/var/folders/xy/T/#{private_folder_name}/[0-9a-f]{20}\.sock\z})
    end
  end

  {nil, "", "/", "//", "tmp"}.each do |tmpdir|
    it "puts the socket in the user's own folder in /tmp when TMPDIR is #{tmpdir.inspect}" do
      with_env("TMPDIR": tmpdir) do
        Crystal::InferReuse.socket_path(%w(--incremental app.cr))
          .should match(%r{\A/tmp/#{private_folder_name}/[0-9a-f]{20}\.sock\z})
      end
    end
  end

  it "gives the same build the same socket in the user's own folder" do
    first = Crystal::InferReuse.socket_path(%w(--incremental app.cr))
    File.basename(File.dirname(first)).should eq(private_folder_name)
    Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should eq(first)
  end
end

describe "Crystal::InferReuse::PrivateFolder.prepare" do
  it "makes a missing folder with mode 0700 and accepts it" do
    with_scratch_folder do |scratch|
      folder = File.join(scratch, private_folder_name)
      Crystal::InferReuse::PrivateFolder.prepare(folder, own_uid).should be_nil
      mode_of(folder).should eq(0o700)
    end
  end

  it "accepts an existing folder of mode 0700" do
    with_scratch_folder do |scratch|
      Crystal::InferReuse::PrivateFolder.prepare(scratch, own_uid).should be_nil
    end
  end

  {0o701, 0o710, 0o755, 0o777}.each do |mode|
    it "refuses an existing folder of mode #{mode.to_s(8)} and leaves its mode as it is" do
      with_scratch_folder do |scratch|
        folder = File.join(scratch, private_folder_name)
        Dir.mkdir(folder)
        File.chmod(folder, mode)
        Crystal::InferReuse::PrivateFolder.prepare(folder, own_uid)
          .should eq("other users have access to it (mode #{mode.to_s(8)})")
        mode_of(folder).should eq(mode)
      end
    end
  end

  it "refuses a symbolic link to a folder of mode 0700" do
    with_scratch_folder do |scratch|
      target = File.join(scratch, "target")
      Dir.mkdir(target, 0o700)
      folder = File.join(scratch, private_folder_name)
      File.symlink(target, folder)
      Crystal::InferReuse::PrivateFolder.prepare(folder, own_uid).should eq("it is a symlink, not a folder")
    end
  end

  it "refuses a file in place of the folder" do
    with_scratch_folder do |scratch|
      folder = File.join(scratch, private_folder_name)
      File.write(folder, "")
      Crystal::InferReuse::PrivateFolder.prepare(folder, own_uid).should eq("it is a file, not a folder")
    end
  end

  it "refuses a folder that belongs to another user" do
    with_scratch_folder do |scratch|
      folder_info = File.info(scratch, follow_symlinks: false)
      Crystal::InferReuse::PrivateFolder.problem_with(folder_info, own_uid &+ 1)
        .should eq("it belongs to user #{own_uid}")
    end
  end

  it "refuses a folder it cannot make" do
    with_scratch_folder do |scratch|
      folder = File.join(scratch, "missing", private_folder_name)
      problem = Crystal::InferReuse::PrivateFolder.prepare(folder, own_uid)
      problem.should_not be_nil
      problem.to_s.should start_with("it cannot be made")
    end
  end
end

describe "Crystal::InferReuse::PrivateFolder.create_file" do
  it "puts a new pid file, mode 0600, in place of a symbolic link instead of writing through it" do
    with_scratch_folder do |scratch|
      other_file = File.join(scratch, "other.txt")
      File.write(other_file, "original\n")
      socket_path = File.join(scratch, SOCKET_NAME)
      File.symlink(other_file, "#{socket_path}.pid")

      Crystal::InferReuse::PrivateFolder.write_pid_file(socket_path)

      File.read(other_file).should eq("original\n")
      File.info("#{socket_path}.pid", follow_symlinks: false).type.file?.should be_true
      File.read("#{socket_path}.pid").should eq("#{Process.pid}\n")
      mode_of("#{socket_path}.pid").should eq(0o600)
    end
  end

  it "makes a new log, mode 0600, in place of a symbolic link instead of appending through it" do
    with_scratch_folder do |scratch|
      other_file = File.join(scratch, "other.txt")
      File.write(other_file, "original\n")
      log_path = File.join(scratch, "#{SOCKET_NAME}.log")
      File.symlink(other_file, log_path)

      log = Crystal::InferReuse::PrivateFolder.create_file(log_path, append: true)
      log << "logged\n"
      log.close

      File.read(other_file).should eq("original\n")
      File.read(log_path).should eq("logged\n")
      mode_of(log_path).should eq(0o600)
    end
  end

  it "replaces an existing pid file of mode 0644 with one of mode 0600" do
    with_scratch_folder do |scratch|
      socket_path = File.join(scratch, SOCKET_NAME)
      File.write("#{socket_path}.pid", "1\n")
      File.chmod("#{socket_path}.pid", 0o644)
      Crystal::InferReuse::PrivateFolder.write_pid_file(socket_path)
      File.read("#{socket_path}.pid").should eq("#{Process.pid}\n")
      mode_of("#{socket_path}.pid").should eq(0o600)
    end
  end
end

describe "Crystal::InferReuse::PrivateFolder.same_user?" do
  it "accepts a peer of the same user" do
    Crystal::InferReuse::PrivateFolder.same_user?(own_uid, own_uid).should be_true
  end

  it "refuses a peer of another user" do
    Crystal::InferReuse::PrivateFolder.same_user?(own_uid &+ 1, own_uid).should be_false
  end

  it "refuses a peer whose user is unknown" do
    Crystal::InferReuse::PrivateFolder.same_user?(nil, own_uid).should be_false
  end
end

describe "Crystal::InferReuse::PrivateFolder.peer_uid" do
  it "gives the user of the process at the other end of a Unix socket" do
    with_scratch_folder do |scratch|
      socket_path = File.join(scratch, "p.sock")
      listener = UNIXServer.new(socket_path)
      client = UNIXSocket.new(socket_path)
      server_side = listener.accept
      begin
        Crystal::InferReuse::PrivateFolder.peer_uid(client).should eq(own_uid)
        Crystal::InferReuse::PrivateFolder.peer_uid(server_side).should eq(own_uid)
      ensure
        server_side.close
        client.close
        listener.close
      end
    end
  end
end

describe "Crystal::InferReuse::Server.bind" do
  it "binds the socket with mode 0600 under a umask of 022" do
    with_scratch_folder do |scratch|
      socket_path = File.join(scratch, "b.sock")
      old_mask = LibC.umask(0o022)
      begin
        listener = Crystal::InferReuse::Server.bind(socket_path)
      ensure
        LibC.umask(old_mask)
      end
      begin
        mode_of(socket_path).should eq(0o600)
        File.info(socket_path, follow_symlinks: false).type.socket?.should be_true
      ensure
        listener.try &.close
      end
    end
  end
end

describe "Crystal::InferReuse::Server.accept_client_of_user" do
  it "closes a connection from a process of another user and goes on waiting" do
    with_scratch_folder do |scratch|
      socket_path = File.join(scratch, "a.sock")
      listener = UNIXServer.new(socket_path)
      accepted = Channel(UNIXSocket?).new(1)
      spawn { accepted.send(Crystal::InferReuse::Server.accept_client_of_user(listener, own_uid &+ 1)) }

      client = UNIXSocket.new(socket_path)
      client.read_timeout = 10.seconds
      client.gets.should be_nil
      client.close

      listener.close
      accepted.receive.should be_nil
    end
  end

  it "returns a connection from a process of the same user" do
    with_scratch_folder do |scratch|
      socket_path = File.join(scratch, "a.sock")
      listener = UNIXServer.new(socket_path)
      accepted = Channel(UNIXSocket?).new(1)
      spawn { accepted.send(Crystal::InferReuse::Server.accept_client_of_user(listener, own_uid)) }

      client = UNIXSocket.new(socket_path)
      server_side = accepted.receive
      begin
        server_side.should_not be_nil
        server_side.try &.puts("ready")
        client.read_timeout = 10.seconds
        client.gets.should eq("ready")
      ensure
        server_side.try &.close
        client.close
        listener.close
      end
    end
  end
end
