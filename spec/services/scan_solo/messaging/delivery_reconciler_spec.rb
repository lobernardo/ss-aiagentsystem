# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ScanSolo::Messaging::DeliveryReconciler do
  let(:account) { create(:account, scansolo_enabled: true) }
  let(:channel) { create(:channel_whatsapp, account: account, sync_templates: false) }
  let(:inbox) { channel.inbox }
  let(:contact) { create(:contact, account: account) }
  let(:contact_inbox) { create(:contact_inbox, inbox: inbox, contact: contact, source_id: '5511955554444') }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox) }
  let(:opportunity) do
    ScanSolo::PipelineOpportunity.create!(account: account, contact: contact, conversation: conversation, stage: :qualificado)
  end

  before { stub_request(:post, 'https://waba.360dialog.io/v1/configs/webhook') }

  def template_message(origin:, inbox: self.inbox, conversation: self.conversation)
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing,
                     additional_attributes: { 'scansolo_origin' => origin })
  end

  describe 'cadence attempts (RF-27)' do
    let(:definition) { ScanSolo::CadenceDefinition.create!(stage: 'novo_lead', version: 1, offsets: [2, 24]) }
    let(:enrollment) { ScanSolo::Cadence::EnrollmentService.call(opportunity: opportunity, cadence_definition: definition) }
    let(:attempt) { enrollment.attempts.order(:step).first }
    let(:message) { template_message(origin: 'cadence') }

    before { ScanSolo::Cadence::AttemptEvidenceRecorder.record_dispatched!(attempt, message: message) }

    it 'marks the attempt sent with sent_at once the native WhatsApp message gets a source_id' do
      message.update!(source_id: 'wamid.accepted')

      described_class.call(message: message)

      expect(attempt.reload).to be_sent
      expect(attempt.sent_at).to be_present
    end

    it 'keeps the attempt dispatched while the provider has not accepted the message' do
      described_class.call(message: message)

      expect(attempt.reload).to be_dispatched
    end

    it 'marks the attempt failed with the native external error' do
      message.update!(status: :failed, external_error: '131047: Re-engagement message')

      described_class.call(message: message)

      expect(attempt.reload).to have_attributes(result: 'failed', external_error: '131047: Re-engagement message')
    end

    it 'is idempotent: a later update never rewrites a reconciled attempt' do
      message.update!(source_id: 'wamid.accepted')
      described_class.call(message: message)
      message.update!(status: :failed, external_error: 'late failure')

      expect { described_class.call(message: message) }.not_to(change { attempt.reload.attributes })
      expect(attempt).to be_sent
    end

    it 'counts a persisted non-failed message on a non-WhatsApp inbox as accepted' do
      web_inbox = create(:inbox, account: account)
      web_conversation = create(:conversation, account: account, inbox: web_inbox, contact: contact)
      web_attempt = enrollment.attempts.order(:step).second
      web_message = template_message(origin: 'cadence', inbox: web_inbox, conversation: web_conversation)
      ScanSolo::Cadence::AttemptEvidenceRecorder.record_dispatched!(web_attempt, message: web_message)

      described_class.call(message: web_message)

      expect(web_attempt.reload).to be_sent
    end

    it 'is reached through the native message_updated event (CT-09)' do
      message.update!(source_id: 'wamid.accepted')

      ScanSolo::ConversationListener.instance.message_updated(
        Events::Base.new('message_updated', Time.zone.now, { message: message })
      )

      expect(attempt.reload).to be_sent
    end
  end

  # RF-13 replaces the OC/RF-30 expectations: `sent` / proposta_enviada follow the proposal e-mail confirmed by its
  # native `source_id`, and the WhatsApp notice only goes out after that commit.
  describe 'proposal e-mail (RF-13, RF-14)' do
    let(:email_conversation) { create(:conversation, account: account, inbox: create(:channel_email, account: account).inbox, contact: contact) }
    let(:quote_request) do
      ScanSolo::QuoteRequest.create!(account: account, opportunity: opportunity, correlation_id: SecureRandom.uuid, status: :replied,
                                     commercial: { 'total_value' => '1000.00' })
    end
    let(:proposal) { ScanSolo::Proposal.create!(opportunity: opportunity, email_conversation: email_conversation) }
    let(:message) { template_message(origin: 'proposal_email', inbox: email_conversation.inbox, conversation: email_conversation) }
    let!(:version) do
      proposal.versions.create!(status: :approved, quote_request: quote_request, value: 1000, currency: 'BRL',
                                artifact_url: 'https://x.test/a.pdf', approved_at: Time.current, sent_message: message)
    end
    let(:stage_events) { ScanSolo::PipelineStageEvent.where(opportunity: opportunity) }
    let(:notices) { conversation.messages.where("additional_attributes ->> 'scansolo_origin' = 'proposal_notice'") }

    before do
      ScanSolo::CadenceDefinition.create!(stage: 'proposta_enviada', version: 1, offsets: [24, 72, 168])
      channel.update!(message_templates: [{ 'name' => 'scansolo_proposta_aviso_email', 'language' => 'pt_BR', 'status' => 'APPROVED',
                                            'components' => [{ 'type' => 'BODY', 'text' => 'Olá, enviamos a proposta para o seu e-mail.' }] }])
    end

    def audits(event_type)
      ScanSolo::AuditEvent.where(event_type: event_type, subject: opportunity)
    end

    it 'keeps the version approved, the stage and 0 notices while the e-mail has no source_id' do
      described_class.call(message: message)

      expect(version.reload).to be_approved
      expect(opportunity.reload).to be_qualificado
      expect(notices.count).to eq(0)
    end

    it 'marks the version sent, moves the stage, enrolls the cadence and sends 1 notice after the commit once accepted' do
      message.update!(source_id: '<proposal@scansolo.example>')

      ActiveRecord::Base.transaction do
        described_class.call(message: message)
        expect(notices.count).to eq(0)
      end

      expect(version.reload).to have_attributes(status: 'sent', notice_message_id: notices.sole.id)
      expect(opportunity.reload).to be_proposta_enviada
      expect(stage_events.count).to eq(1)
      expect(opportunity.cadence_enrollments.active.sole.cadence_definition.stage).to eq('proposta_enviada')
      expect(audits('proposal.sent').sole).to have_attributes(correlation_id: quote_request.correlation_id)
    end

    it 'sends 1 notice across 2 reconciliations (RF-12, RNF-02)' do
      message.update!(source_id: '<proposal@scansolo.example>')

      2.times { described_class.call(message: message) }

      expect(notices.count).to eq(1)
      expect(audits('proposal.sent').count).to eq(1)
      expect(stage_events.count).to eq(1)
    end

    it 'fails the version with the external error, leaving the stage and sending 0 notices' do
      message.update!(status: :failed, external_error: 'SMTP 550 mailbox unavailable')

      described_class.call(message: message)

      expect(version.reload).to have_attributes(status: 'failed', failure_reason: 'SMTP 550 mailbox unavailable')
      expect(audits('proposal.delivery_failed').sole).to have_attributes(correlation_id: quote_request.correlation_id)
      expect(opportunity.reload).to be_qualificado
      expect(notices.count).to eq(0)
    end

    it 'fails a sent version on a later e-mail failure with 1 audit, keeping stage and enrollment' do
      message.update!(source_id: '<proposal@scansolo.example>')
      described_class.call(message: message)
      message.update!(status: :failed, external_error: 'bounced')

      expect { 2.times { described_class.call(message: message) } }.not_to change(stage_events, :count)

      expect(version.reload).to have_attributes(status: 'failed', failure_reason: 'bounced')
      expect(audits('proposal.delivery_failed_after_sent').count).to eq(1)
      expect(opportunity.reload).to be_proposta_enviada
      expect(opportunity.cadence_enrollments.active.count).to eq(1)
    end

    it 'records 1 lead_notice_failed on a failed notice and keeps the version sent (RF-14)' do
      message.update!(source_id: '<proposal@scansolo.example>')
      described_class.call(message: message)
      notice = notices.sole
      notice.update!(status: :failed, external_error: '131026: Message undeliverable')

      2.times { described_class.call(message: notice) }

      expect(version.reload).to have_attributes(status: 'sent', notice_failure_reason: '131026: Message undeliverable')
      expect(audits('proposal.lead_notice_failed').sole).to have_attributes(correlation_id: quote_request.correlation_id)
      expect(audits('proposal.lead_notice_failed').sole.payload).to include('message_id' => notice.id)
    end

    it 'is reached through the native message_updated event of the proposal e-mail (CT-09)' do
      message.update!(source_id: '<proposal@scansolo.example>')

      ScanSolo::ConversationListener.instance.message_updated(
        Events::Base.new('message_updated', Time.zone.now, { message: message })
      )

      expect(version.reload).to be_sent
    end
  end

  describe 'manual lead initial template (RF-08)' do
    let(:message) { template_message(origin: 'manual_lead') }
    let(:audits) { ScanSolo::AuditEvent.where(subject: opportunity, event_type: 'pipeline.manual_lead_template_failed') }

    before { opportunity }

    it 'records one audit with the native external error, even after a later message_updated' do
      message.update!(status: :failed, external_error: '131026: Message undeliverable')
      event = Events::Base.new('message_updated', Time.zone.now, { message: message })

      ScanSolo::ConversationListener.instance.message_updated(event)
      ScanSolo::ConversationListener.instance.message_updated(event)

      expect(audits.count).to eq(1)
      expect(audits.first.payload).to eq('message_id' => message.id, 'external_error' => '131026: Message undeliverable')
    end

    it 'records nothing while the message is accepted' do
      message.update!(source_id: 'wamid.manual')

      described_class.call(message: message)

      expect(audits.count).to eq(0)
    end
  end

  describe 'AI reply (correção de loops RF-08, CT-02)' do
    let(:message) { template_message(origin: 'ai') }
    let(:notes) { conversation.messages.where(private: true) }
    let(:failures) { ScanSolo::AuditEvent.where(subject: opportunity, event_type: 'ai_reply.delivery_failed') }

    before { opportunity }

    it 'posts 1 private note and records 1 audit across 2 reconciliations, without sending again' do
      message.update!(status: :failed, external_error: '131047: Re-engagement message')

      expect { 2.times { described_class.call(message: message) } }.not_to(change { conversation.messages.where(private: false).count })

      expect(notes.sole.content).to eq(I18n.t('scan_solo.delivery.ai_reply_failed', reason: '131047: Re-engagement message'))
      expect(failures.sole.payload).to eq('message_id' => message.id, 'external_error' => '131047: Re-engagement message')
    end

    it 'records each failed message on its own' do
      other = template_message(origin: 'ai')
      [message, other].each do |reply|
        reply.update!(status: :failed, external_error: 'erro')
        described_class.call(message: reply)
      end

      expect(notes.count).to eq(2)
      expect(failures.count).to eq(2)
    end

    it 'truncates in the note an error longer than 200 characters' do
      message.update!(status: :failed, external_error: 'x' * 300)

      described_class.call(message: message)

      expect(notes.sole.content).to eq(I18n.t('scan_solo.delivery.ai_reply_failed', reason: "#{'x' * 197}..."))
    end

    %w[sent delivered read].each do |status|
      it "writes nothing for an accepted reply with status #{status}" do
        message.update!(status: status, source_id: 'wamid.accepted')

        described_class.call(message: message)

        expect(notes.count).to eq(0)
        expect(failures.count).to eq(0)
      end
    end
  end

  describe 'quote request and update e-mails (RF-18 case B)' do
    let(:email_conversation) { create(:conversation, account: account, inbox: create(:channel_email, account: account).inbox) }
    let!(:quote_request) do
      ScanSolo::QuoteRequest.create!(account: account, opportunity: opportunity, email_conversation: email_conversation,
                                     correlation_id: SecureRandom.uuid)
    end
    let(:notes) { conversation.messages.where(private: true) }
    let(:failures) { ScanSolo::AuditEvent.where(event_type: 'quote_request.delivery_failed', correlation_id: quote_request.correlation_id) }

    def quote_message(origin)
      create(:message, account: account, inbox: email_conversation.inbox, conversation: email_conversation, message_type: :outgoing,
                       content_attributes: { 'to_emails' => ['comercial@scansolo.com.br'] },
                       additional_attributes: { 'scansolo_origin' => origin })
    end

    def message_updated(message)
      ScanSolo::ConversationListener.instance.message_updated(Events::Base.new('message_updated', Time.zone.now, { message: message }))
    end

    it 'posts 1 private note and records 1 delivery_failed right away, with no new message in the thread' do
      message = quote_message('quote_request_email')
      message.update!(status: :failed, external_error: 'SMTP 550 mailbox unavailable')

      expect { message_updated(message) }.not_to change(email_conversation.messages, :count)

      expect(notes.sole.content).to include('SMTP 550 mailbox unavailable')
      expect(failures.sole.payload).to include('message_id' => message.id, 'result' => 'SMTP 550 mailbox unavailable',
                                               'recipient' => 'comercial@scansolo.com.br')
    end

    it 'is idempotent: a 2nd identical message_updated keeps 1 note and 1 delivery_failed' do
      message = quote_message('quote_request_email')
      message.update!(status: :failed, external_error: 'SMTP 550 mailbox unavailable')

      2.times { message_updated(message) }

      expect(notes.count).to eq(1)
      expect(failures.count).to eq(1)
      expect(email_conversation.messages.count).to eq(1)
    end

    it 'handles a failed update e-mail the same way' do
      message = quote_message('quote_request_update')
      message.update!(status: :failed, external_error: 'SMTP 552 message size exceeds')

      described_class.call(message: message)

      expect(notes.count).to eq(1)
      expect(failures.sole.payload).to include('message_id' => message.id, 'result' => 'SMTP 552 message size exceeds')
    end

    it 'does nothing once the e-mail is accepted (source_id)' do
      message = quote_message('quote_request_email')
      message.update!(source_id: '<quote@scansolo.example>')

      message_updated(message)

      expect(notes).to be_empty
      expect(failures).to be_empty
    end
  end
end
