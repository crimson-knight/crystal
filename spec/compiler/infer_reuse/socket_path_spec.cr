require "../../spec_helper"

# The build server is a Unix-only feature (it forks).
{% skip_file unless flag?(:unix) %}

describe "Crystal::InferReuse.socket_path_in" do
  socket_name = "crystal-infer-0123456789abcdef0123.sock"
  limit = Socket::UNIXAddress::MAX_PATH_SIZE

  it "puts the socket in the temporary folder" do
    Crystal::InferReuse.socket_path_in(socket_name, "/var/folders/ab/cd/T").should eq("/var/folders/ab/cd/T/#{socket_name}")
  end

  it "puts the socket in the temporary folder when the path is exactly as long as a socket address holds" do
    folder = "/" + "a" * (limit - socket_name.bytesize - 2)
    path = Crystal::InferReuse.socket_path_in(socket_name, folder)
    path.bytesize.should eq(limit)
    path.should eq("#{folder}/#{socket_name}")
  end

  it "puts the socket in /tmp when the path is one byte longer than a socket address holds" do
    folder = "/" + "a" * (limit - socket_name.bytesize - 1)
    "#{folder}/#{socket_name}".bytesize.should eq(limit + 1)
    Crystal::InferReuse.socket_path_in(socket_name, folder).should eq("/tmp/#{socket_name}")
  end

  it "puts the socket in /tmp for an empty folder" do
    Crystal::InferReuse.socket_path_in(socket_name, "").should eq("/tmp/#{socket_name}")
  end

  it "puts the socket in /tmp for a relative folder" do
    Crystal::InferReuse.socket_path_in(socket_name, "tmp").should eq("/tmp/#{socket_name}")
    Crystal::InferReuse.socket_path_in(socket_name, "./tmp").should eq("/tmp/#{socket_name}")
  end
end

describe "Crystal::InferReuse.socket_path" do
  it "follows TMPDIR" do
    with_env("TMPDIR": "/private/var/folders/xy/T/") do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should match(%r{\A/private/var/folders/xy/T/crystal-infer-[0-9a-f]{20}\.sock\z})
    end
  end

  it "uses /tmp when TMPDIR is empty" do
    with_env("TMPDIR": "") do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should match(%r{\A/tmp/crystal-infer-[0-9a-f]{20}\.sock\z})
    end
  end

  it "uses /tmp when TMPDIR is /" do
    with_env("TMPDIR": "/") do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should match(%r{\A/tmp/crystal-infer-[0-9a-f]{20}\.sock\z})
    end
  end

  it "uses /tmp when TMPDIR is relative" do
    with_env("TMPDIR": "tmp") do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should match(%r{\A/tmp/crystal-infer-[0-9a-f]{20}\.sock\z})
    end
  end

  it "uses /tmp when TMPDIR is not set" do
    with_env("TMPDIR": nil) do
      Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should match(%r{\A/tmp/crystal-infer-[0-9a-f]{20}\.sock\z})
    end
  end

  it "gives the same build the same socket" do
    Crystal::InferReuse.socket_path(%w(--incremental app.cr)).should eq(Crystal::InferReuse.socket_path(%w(--incremental app.cr)))
  end
end
