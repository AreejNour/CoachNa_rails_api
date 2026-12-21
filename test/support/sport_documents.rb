require "support/banner_images"

# Sport documents and their files, as admin and owners make them.
module SportDocuments
  include BannerImages

  def sport_document(name, sport: "football", clients: false, **attrs)
    SportDocument.create!(sport_id: sport_id(sport), name_en: name, name_ar: "ع #{name}", from_academy_coach: true, show_to_clients: clients, **attrs)
  end

  def swimming(name = "Lifeguard card") = SportDocument.active.find_by!(sport_id: sport_id("swimming"), name_en: name)

  def sport_file(coach, document, status = "waiting", **attrs)
    SportDocumentFile.create!(sport_document: document, provider_id: coach.provider_id, gym_user: coach, file_key: "sport-documents/#{SecureRandom.uuid}.jpg",
                              file_mime: "image/jpeg", status: status, rejection_reason: ("Blurry" if status == "rejected"), **attrs)
  end

  def documents_of(coach) = ProviderApp::CoachDocumentsDto.load([ coach ]).for(coach)

  def photo = upload(png(800, 500), type: "image/png", name: "card.png")
  def pdf(bytes = "%PDF-1.7 a certificate", name: "certificate.pdf") = upload(bytes, type: "application/pdf", name: name)
end
