module ProviderApp
  # What an academy's owner hears about CoachNa's decisions on their coaches and the documents. The words avoid "he" and "she".
  class CoachNoticeService
    # `email`: whether it is emailed too. `fix`: it asks the owner to change something.
    Notice = Data.define(:owner, :type, :title, :body, :data, :email, :fix)

    SPORTS = {
      "football" => { ar: "كرة القدم", en: "football" }, "swimming" => { ar: "السباحة", en: "swimming" }, "tennis" => { ar: "التنس", en: "tennis" },
      "padel" => { ar: "البادل", en: "padel" }, "basketball" => { ar: "كرة السلة", en: "basketball" }, "volleyball" => { ar: "الكرة الطائرة", en: "volleyball" },
      "martial_arts" => { ar: "الفنون القتالية", en: "martial arts" }, "gymnastics" => { ar: "الجمباز", en: "gymnastics" },
      "athletics" => { ar: "ألعاب القوى", en: "athletics" }, "fitness" => { ar: "اللياقة والقوة", en: "fitness" }, "yoga" => { ar: "اليوجا", en: "yoga" }
    }.freeze
    # What an approved coach still needs before clients can book.
    APPROVED = {
      academy_waits: { ar: "سيرى العملاء الحصص بعد الموافقة على الأكاديمية أيضًا.", en: "Clients will see the sessions once your academy is approved too." },
      no_times: { ar: "أضف المواعيد الأسبوعية ليتمكن العملاء من الحجز.", en: "Add weekly times so clients can book." },
      gaps: { ar: "ما زال ينقص شيء ليجدك العملاء. افتح التطبيق لمعرفته.", en: "Something is still missing before clients can find you. Open the app to see it." },
      open: { ar: "يمكن للعملاء الحجز الآن.", en: "Clients can book now." }
    }.freeze

    def initialize(coach, owner:) = (@coach, @owner = coach, owner)

    # `standing`: a key of APPROVED.
    def approved(standing) = notice({ ar: "تمت الموافقة على #{name}", en: "#{name} is approved" }, APPROVED.fetch(standing))
    def rejected(reason) = notice({ ar: "مطلوب تعديل: #{name}", en: "#{name} needs a change" }, { ar: reason, en: reason }, fix: true)

    # An approved coach's last missing document of a sport.
    def sport_opened(sport)
      named = SPORTS.fetch(sport)
      notice({ ar: "حصص #{named[:ar]} مع #{name} متاحة الآن", en: "#{name} can now take #{named[:en]} clients" },
             { ar: "تمت الموافقة على كل مستندات #{named[:ar]}.", en: "Every #{named[:en]} document is approved." })
    end

    def file_rejected(document, reason)
      notice({ ar: "#{name}: مطلوب تعديل في #{document.name_ar}", en: "#{name}: #{document.name_en} needs a change" }, { ar: reason, en: reason }, fix: true)
    end

    # Admin asks a sport for a new document: to each owner with a coach of that sport.
    def self.document_added(owner, document)
      named = SPORTS.fetch(document[:sport])
      Notice.new(owner: owner, type: "coach_status", title: { ar: "مستند جديد مطلوب في #{named[:ar]}", en: "#{named[:en].upcase_first} needs a new document" },
                 body: { ar: "#{document[:name_ar]}. أضفه لكل مدرب في هذه الرياضة ليتمكن العملاء من الحجز.", en: "#{document[:name_en]}. Add it for each coach of this sport, so clients can book." },
                 data: { screen: "provider_coaches" }, email: false, fix: false)
    end

    private

    def name = @coach.name

    def notice(title, body, fix: false)
      Notice.new(owner: @owner, type: "coach_status", title: title, body: body, data: { screen: "provider_coach", coachId: @coach.id }, email: true, fix: fix)
    end
  end
end
