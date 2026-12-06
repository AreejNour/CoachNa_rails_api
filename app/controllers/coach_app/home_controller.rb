module CoachApp
  class HomeController < BaseController
    def show
      render_success(Home.summary(current_coach))
    end
  end
end
