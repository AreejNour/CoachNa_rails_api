# Locks: none beyond the rows it changes. Two admins at once: only the first finds the report open.
module Admin
  # Closes every open report of the same thing with one answer, and hides the thing when that is the answer. False when the report
  # was decided meanwhile.
  class ReportDecisionWriter
    def self.save!(report:, outcome:, admin_id:, now: Time.current)
      ContentReport.transaction do
        closed = ContentReport.open.where(target_type: report["target_type"], target_id: report["target_id"])
                              .update_all(status: "closed", outcome: outcome, decided_by: admin_id, decided_at: now)
        next false if closed.zero?

        hide!(report, now) if outcome == "hidden"
        true
      end
    end

    def self.hide!(report, now)
      if report["target_type"] == "message"
        Message.where(id: report["target_id"], hidden_at: nil).update_all(hidden_at: now)
      else
        TrainingReview.where(id: report["target_id"]).update_all(status: "hidden")
      end
    end
    private_class_method :hide!
  end
end
