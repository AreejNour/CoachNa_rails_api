module ProviderApp
  class SignupsController < ApplicationController
    def request_otp
      render_success(Signup.request_otp(phone: params[:phone], country: params[:country], lang: params[:lang]))
    end

    def check_otp
      render_success(Signup.check_code(phone: params[:phone], country: params[:country], code: params[:code]))
    end

    def verify
      data = Signup.verify(
        phone: params[:phone], country: params[:country], code: params[:code],
        password: params[:password], name: params[:name], email: params[:email], kind: params[:kind],
        owner_name: params[:ownerName], language: params[:language]
      )
      render_success(data, status: :created)
    end
  end
end
