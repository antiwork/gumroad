# frozen_string_literal: true

require "spec_helper"

describe RescueSmtpErrors do
  let(:mailer_class) do
    Class.new(ActionMailer::Base) do
      include RescueSmtpErrors

      def welcome
        # We need a body to not render views
        mail(from: "foo@bar.com", body: "")
      end
    end
  end

  describe "rescue from SMTP exceptions" do
    let(:user) { create(:user) }

    context "when exception class is ArgumentError" do
      it "raises on messages other than blank-to-address" do
        allow_any_instance_of(mailer_class).to receive(:welcome).and_raise(ArgumentError)

        expect { mailer_class.welcome.deliver_now }.to raise_error(ArgumentError)
      end

      it "does not raise on blank smtp to address" do
        allow_any_instance_of(mailer_class).to receive(:welcome).and_raise(ArgumentError.new("SMTP To address may not be blank"))

        expect { mailer_class.welcome.deliver_now }.to_not raise_error
      end
    end

    it "does not raise Net::SMTPSyntaxError" do
      allow_any_instance_of(mailer_class).to receive(:welcome).and_raise(Net::SMTPSyntaxError.new(nil))

      expect { mailer_class.welcome.deliver_now }.to_not raise_error
    end

    it "does not raise Net::SMTPAuthenticationError" do
      allow_any_instance_of(mailer_class).to receive(:welcome).and_raise(Net::SMTPAuthenticationError.new(nil))

      expect { mailer_class.welcome.deliver_now }.to_not raise_error
    end

    it "does not raise Net::SMTPFatalError" do
      allow_any_instance_of(mailer_class).to receive(:welcome).and_raise(Net::SMTPFatalError.new(nil))

      expect { mailer_class.welcome.deliver_now }.to_not raise_error
    end

    context "when the provider refuses the message at delivery" do
      before { stub_const("RescuedMailer", mailer_class) }

      def refuse_with(line)
        allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::SMTPFatalError.new(Net::SMTP::Response.parse(line)))
      end

      it "raises a rate limit as a temporary failure" do
        refuse_with("550 Too many requests. You can only make 250 requests per second.")

        expect { RescuedMailer.welcome.deliver_now }.to raise_error(Net::SMTPServerBusy, /Too many requests/)
      end

      it "logs the reason of a permanent rejection and does not raise" do
        refuse_with("550 Invalid `to` field.")
        allow(Rails.logger).to receive(:error)

        expect { RescuedMailer.welcome.deliver_now }.to_not raise_error
        expect(Rails.logger).to have_received(:error).with("Mailer Error: Net::SMTPFatalError: 550 Invalid `to` field.")
      end
    end
  end
end
