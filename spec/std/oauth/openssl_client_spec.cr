require "spec"
require "oauth"
require "openssl"

# Stops a request in a `before_request` callback, after OAuth has signed it
# and before the client opens a connection.
private class SignedRequestCaptured < Exception
  getter request : HTTP::Request

  def initialize(@request : HTTP::Request)
    super("signed request captured")
  end
end

describe OAuth do
  it "signs an https base string for a client given an OpenSSL context" do
    client = HTTP::Client.new("example.com", tls: OpenSSL::SSL::Context::Client.new)
    client.uses_tls?.should be_true
    OAuth.authenticate(client, "token", "token_secret", "consumer_key", "consumer_secret")
    client.before_request { |request| raise SignedRequestCaptured.new(request) }

    captured = expect_raises(SignedRequestCaptured) { client.get("/resource") }
    request = captured.request
    header = request.headers["Authorization"]
    timestamp = header[/oauth_timestamp="(\d+)"/, 1]
    nonce = header[/oauth_nonce="([^"]+)"/, 1]
    signature = OAuth::Signature.new("consumer_key", "consumer_secret", "token", "token_secret")

    signature.base_string(request, true, timestamp, nonce).should start_with("GET&https%3A%2F%2Fexample.com%2Fresource&")
    header.should eq signature.authorization_header(request, true, timestamp, nonce)
    header.should_not eq signature.authorization_header(request, false, timestamp, nonce)
  end
end
