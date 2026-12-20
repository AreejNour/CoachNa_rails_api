module ProviderApp
  # Accounts of private coaches, academy owners and their coaches. Deleting one: who is marked deleted, what of them is
  # erased, and who is told. Works on what was loaded; never reads or saves.
  class AccountService
    # CoachNa had closed these: if the same phone signs up again, the team is told (PhoneMark).
    CLOSED_BY_US = %w[rejected suspended deactivated].freeze
    # `phone`: the real one, whose waiting sign-in codes go too. `mark`: what is kept of it, only for the owner of a place
    # CoachNa had closed.
    Person = Data.define(:id, :phone, :mark, :version)
    Place = Data.define(:id, :version)
    # `place`: the academy or private coach that goes with its owner (nil for an academy coach). `tell_owner`: the owner
    # to tell that an academy coach left (nil otherwise).
    Erase = Data.define(:people, :place, :sport_file_keys, :document_paths, :tell_owner, :leaving_name)

    def initialize(account) = @account = account

    # An owner or private coach takes the whole place and everyone in it; an academy coach only themselves.
    def erase
      people = @account.members.map { Person.new(id: _1.id, phone: _1.phone, mark: mark(_1), version: @account.version(_1.id)) }
      place = Place.new(id: @account.provider.id, version: @account.version(@account.provider.id)) if @account.owner?
      Erase.new(people: people, place: place, sport_file_keys: @account.sport_file_keys, document_paths: @account.document_paths,
                tell_owner: (@account.owner_id unless @account.owner?), leaving_name: @account.user.name)
    end

    # What stands in the phone column, which can't be empty and must not block the number signing up again.
    def self.placeholder_phone(id) = "deleted-#{id}"

    private

    def mark(person) = (PhoneMark.of(person.phone) if person.is_owner && CLOSED_BY_US.include?(@account.provider.status))
  end
end
