# Money and figures of a private coach or academy: their owner's only. Gyms have neither here.
module TrainingOwnerOnly
  extend ActiveSupport::Concern

  included { before_action :require_training_owner! }

  private

  def require_training_owner!
    raise ApiError.new(403, "forbidden") unless %w[trainer academy].include?(current_provider.kind) && current_gym_user.is_owner
  end
end
