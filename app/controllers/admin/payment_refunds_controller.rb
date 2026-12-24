module Admin
  # The admin's refund of a payment (from the payment pop-up): gives the money back through the
  # payment's gateway and records it (Admin::PaymentRefund). Success or the reason it failed comes
  # back as a flash on the page the form was on.
  class PaymentRefundsController < BaseController
    def create
      payment = Payment.find(params[:payment_id])
      begin
        refund = PaymentRefund.call!(payment: payment, admin: current_admin, amount_piastres: piastres(params[:amount_egp]),
                                     reason: params[:reason], end_subscription: params[:end_subscription] == "1",
                                     expected_remaining: Integer(params[:remaining_piastres].to_s, 10, exception: false),
                                     share_id: params[:share_id].presence)
        ended = params[:end_subscription] == "1" && payment.subscription&.reload&.status == "cancelled"
        flash[:notice] = "Refunded #{helpers.egp(refund.amount_piastres)}" \
                         "#{ended ? '; the subscription ended' : ''}."
      rescue PaymentRefund::Invalid => e
        flash[:alert] = e.message
      rescue PaymentRefund::RecordingFailed => e
        flash[:alert] = "Paymob refunded #{PaymentRefund.amount_egp(e.amount_piastres)} EGP (ref #{e.provider_ref}) " \
                        "but it could not be recorded. Do not retry — record it manually."
      rescue PaymentGateways::RefundError => e
        flash[:alert] = "The refund failed: #{e.message}"
      end
      redirect_to(safe_admin_return_to(params[:return_to]) || default_return(payment))
    end

    private

    # "100.50" EGP -> 10050 piastres (Arabic digits and separators too); nil for anything that isn't
    # up to 2 decimals (the service refuses nil).
    def piastres(value)
      Admin::Numbers.piastres(value, max_egp: 10_000_000)
    rescue ArgumentError
      nil
    end

    def default_return(payment)
      payment.subscription ? admin_subscription_path(payment.subscription) : admin_client_path(payment.client_id)
    end
  end
end
