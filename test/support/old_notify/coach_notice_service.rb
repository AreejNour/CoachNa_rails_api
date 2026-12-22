# TEMPORARY (notification service, Task 14a; remove in Task 15): today's code, copied before the switch to Notify, so the
# old-vs-new comparisons (test/notify/places_compare_test.rb) can run the old way.
# Unchanged except the namespace (OldNotify) and the old copies it calls.
module ProviderApp
  module OldNotify
    # What an academy's owner hears about CoachNa's decisions on their coaches and the documents. The words avoid "he" and "she".
    class CoachNoticeService
      # `email`: whether it is emailed too. `fix`: it asks the owner to change something.
      Notice = Data.define(:owner, :type, :title, :body, :data, :email, :fix)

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

      # An approved coach's last missing document of a sport. `sport`: a Sport, whose names come from the sports table.
      def sport_opened(sport)
        notice({ ar: "حصص #{sport.name_ar} مع #{name} متاحة الآن", en: "#{name} can now take #{sport.name_en.downcase} clients" },
               { ar: "تمت الموافقة على كل مستندات #{sport.name_ar}.", en: "Every #{sport.name_en.downcase} document is approved." })
      end

      def file_rejected(document, reason)
        notice({ ar: "#{name}: مطلوب تعديل في #{document.name_ar}", en: "#{name}: #{document.name_en} needs a change" }, { ar: reason, en: reason }, fix: true)
      end

      # Admin asks a sport for a new document: to each owner of an academy with that sport in its list. `sport`: the document's Sport.
      def self.document_added(owner, document, sport)
        Notice.new(owner: owner, type: "coach_status", title: { ar: "مستند جديد مطلوب في #{sport.name_ar}", en: "#{sport.name_en} needs a new document" },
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
end
