module ProviderApp
  # The answer to the app once the account is deleted. The app signs out whatever it says.
  class DeleteAccountResponseDto
    def initialize(result) = @result = result

    def as_json(*) = { deleted: true, people: @result.people, placeDeleted: @result.place_deleted }
  end
end
