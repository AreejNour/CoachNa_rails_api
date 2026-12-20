module Admin
  # A sport document's form as its columns. The sport and "Show to clients" are fixed once it is added: a file sent in private never
  # becomes public.
  class SportDocumentMapper
    def self.added(input, now:) = { id: SecureRandom.uuid, **input.to_h, created_at: now, updated_at: now }
    def self.edited(input, now:) = { **input.to_h.slice(:name_en, :name_ar, :from_academy_coach), updated_at: now }
  end
end
