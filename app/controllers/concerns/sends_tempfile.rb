# frozen_string_literal: true

module SendsTempfile
  private
    # The server opens the path that `send_file` gets only after the action has returned. By then
    # nothing else may point to the Tempfile, and Ruby deletes the file of a Tempfile it frees.
    # `rack.tempfiles` keeps it until the response is sent, then Rack::TempfileReaper deletes it.
    def send_tempfile(tempfile, **options)
      (request.env[Rack::RACK_TEMPFILES] ||= []) << tempfile
      tempfile.close
      send_file tempfile.path, **options
    end
end
