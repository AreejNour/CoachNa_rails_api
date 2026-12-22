module ProviderApp
  # Not signed in yet: an invited academy coach claims their account with a code + new password.
  class ActivationsController < ApplicationController
    def request_otp
      render_success(Activation.request_otp(phone: params[:phone], country: params[:country], lang: params[:lang]))
    end

    def activate
      render_success(Activation.activate(phone: params[:phone], country: params[:country],
                                         code: params[:code], password: params[:password],
                                         language: params[:language]))
    end
  end
end
