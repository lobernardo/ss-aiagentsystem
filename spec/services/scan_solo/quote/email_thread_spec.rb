# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ScanSolo::Quote::EmailThread do
  let(:account) { create(:account) }
  let(:channel) do
    create(:channel_email, account: account, email: 'atendimento.comercial@scansolo.com.br', smtp_enabled: true,
                           smtp_address: 'smtp.example.com', smtp_port: 587, smtp_login: 'login', smtp_password: 'secret')
  end
  let(:inbox) { channel.inbox }
  let(:recipient) { 'comercial@scansolo.com.br' }
  let(:subject_line) { 'Solicitação de orçamento #42 — Solar Ltda' }
  let(:email) { ScanSolo::Quote::EmailComposer::Email.new(subject: subject_line, text: "Linha 1\nLinha 2", html: 'Linha 1<br>Linha 2') }
  let(:conversation) { described_class.open!(inbox: inbox, recipient: recipient, subject: subject_line, marker: 'quote_request') }

  # RNF-04: 0 real SMTP. `config/initializers/mailer.rb` falls back to sendmail without SMTP_ADDRESS, and the
  # channel SMTP settings would switch the message to :smtp, so both stay on ActionMailer :test here.
  around do |example|
    original = ActionMailer::Base.delivery_method
    ActionMailer::Base.delivery_method = :test
    example.run
  ensure
    ActionMailer::Base.delivery_method = original
  end

  before do
    allow_any_instance_of(ConversationReplyMailer).to receive(:set_delivery_method) # rubocop:disable RSpec/AnyInstance
    ActionMailer::Base.deliveries.clear
    ScanSolo::AiAgentConfig.draft_for!(account).update!(name: 'Agente', enabled: true, quote_inbox_id: inbox.id, quote_recipient_email: recipient)
    ScanSolo::AiAgent::PublishService.new(account: account).call
  end

  it 'opens a marked conversation without messages for the recipient contact' do
    expect(conversation).to have_attributes(inbox: inbox, messages: be_empty)
    expect(conversation.additional_attributes).to include('mail_subject' => subject_line, 'scansolo_thread' => 'quote_request')
    expect(conversation.contact).to have_attributes(email: recipient, name: 'Comercial')
  end

  it 'reuses the recipient contact on a second open! with a new conversation' do
    conversation

    second = nil
    expect do
      second = described_class.open!(inbox: inbox, recipient: recipient, subject: 'Pedido de negociação #42', marker: 'negotiation_notification')
    end.not_to change(Contact, :count)

    expect(second).not_to eq(conversation)
    expect(second.contact).to eq(conversation.contact)
    expect(second.additional_attributes['scansolo_thread']).to eq('negotiation_notification')
  end

  it 'delivers one native e-mail from the channel to the recipient with the thread subject (CT-03)' do
    message = nil
    perform_enqueued_jobs(only: SendReplyJob) do
      message = described_class.post!(conversation: conversation, recipient: recipient, email: email)
    end

    expect(message).to have_attributes(message_type: 'outgoing', content: "Linha 1\nLinha 2")
    expect(message.content_attributes).to include('to_emails' => [recipient])
    expect(ActionMailer::Base.deliveries.size).to eq(1)

    mail = ActionMailer::Base.deliveries.last
    expect(mail).to have_attributes(from: ['atendimento.comercial@scansolo.com.br'], to: [recipient], subject: subject_line)
    expect((mail.html_part || mail).body.decoded).to include('Linha 1<br>Linha 2')
    expect(mail.message_id).to start_with("conversation/#{conversation.uuid}/messages/#{message.id}@")
  end

  it 'refuses to create the message inside an open transaction (RNF-01)' do
    conversation

    expect do
      ActiveRecord::Base.transaction { described_class.post!(conversation: conversation, recipient: recipient, email: email) }
    end.to raise_error(CustomExceptions::ScanSolo::DeliveryInsideTransaction)
    expect(conversation.messages.count).to eq(0)
  end

  describe 'CC, attachments and origin attributes (CT-05, CT-06)' do
    let(:lead) { create(:contact, account: account, email: 'ana@solar.example') }
    let(:opportunity) do
      ScanSolo::PipelineOpportunity.create!(account: account, contact: lead, stage: :qualificado,
                                            conversation: create(:conversation, account: account, contact: lead))
    end
    let(:approved_at) { Time.current }
    let(:version) { ScanSolo::Proposal.create!(opportunity: opportunity).versions.create!(status: :approved, approved_at: approved_at) }
    let(:pdf) do
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new('%PDF-1.4 proposta'), filename: 'SS-2026-000012.pdf', content_type: 'application/pdf')
    end

    def post_with_extras
      described_class.post!(conversation: conversation, recipient: lead.email, email: email, cc: [recipient], attachments: [pdf],
                            additional_attributes: { 'scansolo_origin' => 'proposal_email', 'scansolo_proposal_version_id' => version.id })
    end

    it 'creates 1 message with the attachment, cc_emails and additional_attributes' do
      message = post_with_extras

      expect(message.attachments.sole.file.blob.checksum).to eq(pdf.checksum)
      expect(message.content_attributes).to include('cc_emails' => [recipient], 'to_emails' => [lead.email])
      expect(message.additional_attributes).to include('scansolo_origin' => 'proposal_email')
      expect(conversation.messages.count).to eq(1)
    end

    it 'delivers 1 e-mail with the Cc header and 1 application/pdf attachment' do
      perform_enqueued_jobs(only: SendReplyJob) { post_with_extras }

      mail = ActionMailer::Base.deliveries.sole
      expect(mail).to have_attributes(to: [lead.email], cc: [recipient])
      expect(mail.attachments.sole).to have_attributes(mime_type: 'application/pdf', filename: 'SS-2026-000012.pdf')
    end

    it 'refuses to create the message inside an open transaction (RNF-01)' do
      conversation

      expect { ActiveRecord::Base.transaction { post_with_extras } }.to raise_error(CustomExceptions::ScanSolo::DeliveryInsideTransaction)
      expect(conversation.messages.count).to eq(0)
    end

    it 'keeps the message without cc_emails and attachments when the extras are omitted' do
      message = described_class.post!(conversation: conversation, recipient: recipient, email: email)

      expect(message.content_attributes).not_to have_key('cc_emails')
      expect(message.attachments).to be_empty
    end

    describe 'refused recipients (correção de loops RF-09, CT-03)' do
      let(:proposal_attributes) { { 'scansolo_origin' => 'proposal_email', 'scansolo_proposal_version_id' => version.id } }
      let(:refusals) { ScanSolo::AuditEvent.where(event_type: 'quote_email.recipient_refused') }

      {
        'the lead with another origin' => lambda {
          { recipient: lead.email, cc: [recipient], additional_attributes: proposal_attributes.merge('scansolo_origin' => 'quote_request_email') }
        },
        'the lead with a version never approved' => lambda {
          version.update!(approved_at: nil)
          { recipient: lead.email, cc: [recipient], additional_attributes: proposal_attributes }
        },
        'the lead with proposal_email and no version id' => lambda {
          { recipient: lead.email, cc: [recipient], additional_attributes: { 'scansolo_origin' => 'proposal_email' } }
        },
        'the lead of an approved version without the commercial CC' => lambda {
          { recipient: lead.email, additional_attributes: proposal_attributes }
        },
        'another address with an approved version' => lambda {
          { recipient: 'outro@example.com', cc: [recipient], additional_attributes: proposal_attributes }
        },
        'another address without origin' => -> { { recipient: 'outro@example.com' } },
        'the commercial with a CC' => lambda {
          { recipient: recipient, cc: ['outro@example.com'], additional_attributes: { 'scansolo_origin' => 'quote_request_email' } }
        }
      }.each do |target, arguments|
        it "refuses #{target}: 0 messages and 1 audit without an address" do
          attributes = instance_exec(&arguments)
          conversation

          expect { described_class.post!(conversation: conversation, email: email, **attributes) }
            .to(raise_error { |error| expect(error.class.name).to eq('CustomExceptions::ScanSolo::RecipientNotAllowed') })

          expect(conversation.messages.count).to eq(0)
          expect(refusals.sole).to have_attributes(
            subject: conversation, payload: { 'origin' => attributes.dig(:additional_attributes, 'scansolo_origin') }
          )
          expect(refusals.sole.payload.to_json).not_to include('@')
        end
      end

      it 'refuses every recipient of an account without a published config' do
        other_conversation = create(:conversation)

        expect { described_class.post!(conversation: other_conversation, recipient: recipient, email: email) }
          .to(raise_error { |error| expect(error.class.name).to eq('CustomExceptions::ScanSolo::RecipientNotAllowed') })
        expect(refusals.sole.subject).to eq(other_conversation)
      end
    end
  end
end
