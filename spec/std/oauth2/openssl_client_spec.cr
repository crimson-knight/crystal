require "spec"
require "oauth2"
require "openssl"

# Stops a request in a `before_request` callback, after the access token has
# signed it and before the client opens a connection.
private class SignedRequestCaptured < Exception
  getter request : HTTP::Request

  def initialize(@request : HTTP::Request)
    super("signed request captured")
  end
end

describe OAuth2::AccessToken::Mac do
  it "signs for port 443 through a client given an OpenSSL context" do
    mac_key = "i-pt1Lir-yAfUdXbt-AXM1gMupK7vDiOK1SZGWkASDc"
    token = OAuth2::AccessToken::Mac.new("3n2-YaAzH67YH9UJ-9CnJ_PS-vSy1MRLM-q7TZknPw", 3600, "hmac-sha-256", mac_key)
    client = HTTP::Client.new("example.com", tls: OpenSSL::SSL::Context::Client.new)
    client.uses_tls?.should be_true
    token.authenticate(client)
    client.before_request { |request| raise SignedRequestCaptured.new(request) }

    captured = expect_raises(SignedRequestCaptured) { client.get("/resource.json") }
    request = captured.request
    request.headers["Host"].should eq "example.com"
    header = request.headers["Authorization"]
    nonce = header[/nonce="([^"]+)"/, 1]
    timestamp = header[/ts="(\d+)"/, 1]
    mac = header[/mac="([^"]+)"/, 1]

    mac.should eq OAuth2::AccessToken::Mac.signature(timestamp, nonce, "GET", "/resource.json", "example.com", 443, "", "hmac-sha-256", mac_key)
    mac.should_not eq OAuth2::AccessToken::Mac.signature(timestamp, nonce, "GET", "/resource.json", "example.com", 80, "", "hmac-sha-256", mac_key)
  end
end
