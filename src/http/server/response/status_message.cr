# Caller-specific typing keeps a String assignment concrete while allowing
# nil to restore the default status message.
class HTTP::Server::Response
  # Sets the status message.
  def status_message=(status_message : String?) : String?
    check_headers
    @status_message = status_message
  end
end
