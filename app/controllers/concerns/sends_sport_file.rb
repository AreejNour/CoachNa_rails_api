# Sends one of a coach's sport files to someone who may see it. Never by a direct link, and never kept by a browser.
module SendsSportFile
  private

  # False when this coach has no such file.
  def send_sport_file(coach, id)
    file = coach.sport_document_files.find_by(id: id)
    return false unless file

    bytes = Storage.current.read(file.file_key)
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data bytes, type: file.file_mime, disposition: "inline"
    true
  rescue Storage::NotFound
    false
  end
end
