require "spec"
require "http/formdata"
require "http/server/response"

describe HTTP::FormData do
  describe ".parse(IO, String)" do
    it "parses formdata" do
      formdata = <<-FORMDATA
        --foo
        Content-Disposition: form-data; name="foo"

        bar
        --foo--
        FORMDATA

      res = nil
      HTTP::FormData.parse(IO::Memory.new(formdata.gsub('\n', "\r\n")), "foo") do |part|
        res = part.body.gets_to_end if part.name == "foo"
      end
      res.should eq("bar")
    end
  end

  describe ".parse(HTTP::Request)" do
    it "parses formdata" do
      formdata = <<-FORMDATA
        --foo
        Content-Disposition: form-data; name="foo"

        bar
        --foo--
        FORMDATA
      headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=foo"}
      request = HTTP::Request.new("GET", "/", headers, formdata.gsub('\n', "\r\n"))

      res = nil
      HTTP::FormData.parse(request) do |part|
        res = part.body.gets_to_end if part.name == "foo"
      end
      res.should eq("bar")
    end

    it "raises on empty body" do
      headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary=foo"}
      req = HTTP::Request.new("GET", "/", headers)
      expect_raises(HTTP::FormData::Error, "body is empty") do
        HTTP::FormData.parse(req) { }
      end
    end

    it "raises on no Content-Type" do
      req = HTTP::Request.new("GET", "/", body: "")
      expect_raises(HTTP::FormData::Error, "could not find boundary in Content-Type") do
        HTTP::FormData.parse(req) { }
      end
    end

    it "raises on invalid Content-Type" do
      headers = HTTP::Headers{"Content-Type" => "multipart/form-data; boundary="}
      req = HTTP::Request.new("GET", "/", headers, body: "")
      expect_raises(HTTP::FormData::Error, "could not find boundary in Content-Type") do
        HTTP::FormData.parse(req) { }
      end
    end
  end

  describe ".parse_content_disposition" do
    context "at the boundary: form-data tokens and quoted values (RFC 7578 section 4.2)" do
      it "matches disposition and parameter names in any ASCII case" do
        ["Form-Data; NAME=a", "form-data ; Name=a", "FORM-DATA; name=a", "Form-Data ; NAME=a"].each do |header|
          field, _ = HTTP::FormData.parse_content_disposition(header)
          field.should eq "a"
        end
        field, file = HTTP::FormData.parse_content_disposition(%q(form-data; name="Field"; FILENAME="A.txt"))
        field.should eq "Field"
        file.filename.should eq "A.txt"
      end

      it "preserves semicolons and escaped quotes inside both quoted values" do
        field, file = HTTP::FormData.parse_content_disposition(%q(form-data; name="a;b"; filename="a\";b"))
        field.should eq "a;b"
        file.filename.should eq %q(a";b)
        _, after = HTTP::FormData.parse_content_disposition(%q(form-data; filename="x;y.txt"; name=a))
        after.filename.should eq "x;y.txt"
      end

      it "allows an explicitly empty quoted name" do
        field, _ = HTTP::FormData.parse_content_disposition(%q(form-data; name=""))
        field.should eq ""
      end

      it "preserves quoted field bytes across a semicolon and a quoted pair" do
        field, file = HTTP::FormData.parse_content_disposition("form-data; name=\"~\x80;\t\\\xFF\"; filename=b")
        field.to_slice.should eq "~\x80;\t\xFF".to_slice
        file.filename.should eq "b"
      end

      it "preserves non-UTF-8 filename bytes after a quoted field" do
        field, file = HTTP::FormData.parse_content_disposition("form-data; name=\"a\"; filename=\"caf\xE9.txt\"")
        field.should eq "a"
        filename = file.filename.should be_a(String)
        filename.to_slice.should eq "caf\xE9.txt".to_slice
      end

      it "allows space and tab between a closing quote and the next delimiter" do
        [" ", "\t"].each do |whitespace|
          field, file = HTTP::FormData.parse_content_disposition("form-data; name=\"a\"#{whitespace}; filename=\"b\"")
          field.should eq "a"
          file.filename.should eq "b"
        end
      end

      it "preserves spaces, brackets and non-ASCII bytes in quoted values" do
        field, file = HTTP::FormData.parse_content_disposition(%q(form-data; name="user[first name]"; filename="résumé.pdf"))
        field.should eq "user[first name]"
        file.filename.should eq "résumé.pdf"
      end
    end

    context "just past the boundary: missing or malformed disposition parameters" do
      it "reports a missing header on a complete multipart part" do
        body = "--edge\r\nContent-Type: text/plain\r\n\r\nx\r\n--edge--\r\n"
        failure = expect_raises(HTTP::FormData::Error) do
          HTTP::FormData.parse(IO::Memory.new(body), "edge") { |_| }
        end
        failure.message.should eq "Failed to parse form-data: Content-Disposition not found"
      end

      it "rejects an empty or different disposition" do
        ["", "attachment; name=a"].each do |header|
          failure = expect_raises(HTTP::FormData::Error) do
            HTTP::FormData.parse_content_disposition(header)
          end
          failure.message.should eq "Invalid Content-Disposition: not form-data"
        end
      end

      it "rejects a missing name" do
        failure = expect_raises(HTTP::FormData::Error) do
          HTTP::FormData.parse_content_disposition("form-data; filename=a")
        end
        failure.message.should eq "Invalid Content-Disposition: no name field"
      end

      it "rejects unquoted non-token values, empty keys and forbidden control bytes" do
        ["name=user[email]", "name=a; filename=résumé.pdf", "=a", "name=\"a\x1Fb\"", "name=\"a\x7Fb\""].each do |parameter|
          failure = expect_raises(HTTP::FormData::Error) do
            HTTP::FormData.parse_content_disposition("form-data; #{parameter}")
          end
          failure.message.should eq "Invalid Content-Disposition: malformed parameter"
        end
      end

      it "rejects an empty token, missing equals sign, partial quotes and dangling escapes" do
        ["name=", "foo", "name=\"a", "name=\"a\\", "name=\"a\\\"", "name=\"a\"b", "name=a b", "name=\"a\rb\"", "name=\"a\nb\""].each do |parameter|
          failure = expect_raises(HTTP::FormData::Error) do
            HTTP::FormData.parse_content_disposition("form-data; #{parameter}")
          end
          failure.message.should eq "Invalid Content-Disposition: malformed parameter"
        end
      end
    end

    it "parses all Content-Disposition fields" do
      name, meta = HTTP::FormData.parse_content_disposition %q(form-data; name=foo; filename="foo\"\\bar\ baz\\"; creation-date="Wed, 12 Feb 1997 16:29:51 -0500"; modification-date="12 Feb 1997 16:29:51 -0500"; read-date="Wed, 12 Feb 1997 16:29:51 -0500"; size=432334)

      name.should eq("foo")
      meta.filename.should eq(%q(foo"\bar baz\))
      meta.creation_time.should eq(Time.utc(1997, 2, 12, 21, 29, 51, nanosecond: 0))
      meta.modification_time.should eq(Time.utc(1997, 2, 12, 21, 29, 51, nanosecond: 0))
      meta.read_time.should eq(Time.utc(1997, 2, 12, 21, 29, 51, nanosecond: 0))
      meta.size.should eq(432334)
    end
  end

  describe ".build(IO, String)" do
    it "builds a message" do
      io = IO::Memory.new
      HTTP::FormData.build(io, "boundary") do |g|
        g.field("foo", "bar")
      end

      expected = <<-MULTIPART
        --boundary
        Content-Disposition: form-data; name="foo"

        bar
        --boundary--
        MULTIPART
      io.to_s.should eq(expected.gsub('\n', "\r\n"))
    end
  end

  describe ".build(HTTP::Server::Response, String)" do
    it "builds a message" do
      io = IO::Memory.new
      response = HTTP::Server::Response.new(io)
      HTTP::FormData.build(response, "boundary") do |g|
        g.field("foo", "bar")
      end
      response.close

      expected = <<-MULTIPART
        HTTP/1.1 200 OK
        Content-Type: multipart/form-data; boundary="boundary"
        Content-Length: 75

        --boundary
        Content-Disposition: form-data; name="foo"

        bar
        --boundary--
        MULTIPART

      io.to_s.should eq(expected.gsub('\n', "\r\n"))
    end
  end
end
