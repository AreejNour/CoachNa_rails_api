module Admin
  # The forms that add a sport, with its documents, and edit one. Raises Invalid with what to write on the form. Runs no query.
  class SportInputValidator
    Invalid = SportDocumentInputValidator::Invalid
    NAME_MAX = 40
    KEY = /\A[a-z][a-z0-9_]{1,39}\z/
    ARABIC_LETTER = /[\p{Arabic}&&\p{L}]/
    DocInput = Data.define(:name_en, :name_ar, :from_academy_coach, :show_to_clients)
    Input = Data.define(:name_en, :name_ar, :icon, :key, :documents)
    EditInput = Data.define(:name_en, :name_ar, :icon, :version)

    class << self
      # `form`: the sport's fields; `documents` is a hash of rows by index (as the form sends them) or a list.
      def call!(form)
        form = form.to_h.with_indifferent_access
        names = names!(form)

        key = slug(names[:name_en])
        raise Invalid, "Start the English name with an English letter, for example Table tennis." unless key.match?(/\A[a-z]/)
        raise Invalid, "Make the English name at least 2 letters long." if key.length < 2
        raise Invalid, "Use a shorter English name." unless key.match?(KEY)

        Input.new(**names, icon: icon!(form), key: key, documents: documents!(rows(form[:documents])))
      end

      # The form that edits a sport: its names and icon only (the key never changes), and `version`, the row's xmin when the
      # page was read.
      def edit!(form)
        form = form.to_h.with_indifferent_access
        raise Invalid, "Open the sport again and save." if form[:version].to_s.strip.empty?

        EditInput.new(**names!(form), icon: icon!(form), version: form[:version].to_s)
      end

      # The key a new sport gets from its English name ("Table tennis" → table_tennis, "Pétanque" → petanque), or nil when none
      # can be made.
      def key(name_en)
        key = slug(name_en)
        key if key.match?(KEY)
      end

      # Accents dropped, lower case, every run of other characters one `_`, no `_` at either end.
      def slug(name_en) = I18n.transliterate(name_en.to_s).downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")

      # The form's document rows in the order they were added.
      def rows(documents)
        return documents.sort_by { |index, _| index.to_s.to_i }.map(&:last) if documents.is_a?(Hash)

        Array(documents)
      end

      private

      def names!(form)
        names = %i[name_en name_ar].to_h { |field| [ field, CoachApp::Input.clean_text(form[field].to_s).squish ] }
        raise Invalid, "Write the sport's name in English and in Arabic." if names.values.any?(&:empty?)
        raise Invalid, "Keep each name to #{NAME_MAX} characters or fewer." if names.values.any? { _1.length > NAME_MAX }
        raise Invalid, "Write the Arabic name in Arabic letters, for example السباحة." unless names[:name_ar].match?(ARABIC_LETTER)

        names
      end

      def icon!(form)
        icon = form[:icon].to_s
        raise Invalid, "Choose an icon." unless SportIcons.valid?(icon)

        icon
      end

      # Each row with today's Sport documents rules; no two rows share a name.
      def documents!(rows)
        documents = rows.each_with_index.map do |row, i|
          DocInput.new(**SportDocumentInputValidator.columns!(row.to_h.with_indifferent_access))
        rescue Invalid => e
          raise Invalid, "Document #{i + 1}: #{e.message}"
        end
        %i[name_en name_ar].each do |field|
          names = documents.map { _1.public_send(field).downcase }
          raise Invalid, "Two documents have the same name. Give each one its own name." if names.uniq.size < names.size
        end
        documents
      end
    end
  end
end
