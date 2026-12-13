# A failure the API reports to the caller, as this HTTP status and message. `extra` adds fields
# to the response, such as what's missing.
class ApiError < StandardError
  attr_reader :status, :extra
  # Which input failed, for the admin forms to name. Internal: never part of the JSON body.
  attr_accessor :field

  def initialize(status, message, **extra)
    super(message)
    @status = status
    @extra = extra
  end
end
