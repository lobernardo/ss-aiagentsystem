# CT-03 / RF-12 / RF-37 / RF-42: a native e-mail thread of the quote inbox.
# `open!` creates the conversation without a message (so it can join the
# caller's transaction), marked with `scansolo_thread` and the thread
# `mail_subject`. `post!` creates the outgoing message only after commit
# (RNF-01); delivery is the native one (`SendReplyJob` →
# `Email::SendOnEmailService` → `ConversationReplyMailer`, From = channel
# e-mail, native Message-ID for threading).
# `post!` also takes CC recipients (`content_attributes.cc_emails`, read by
# the mailer), ActiveStorage blobs created as attachments of the same message
# (so `SendReplyJob` already sees them) and the message
# `additional_attributes` (CT-05, CT-06).
#
# Correção de loops RF-09 / CT-03: `post!` is the single send point of the
# quote inbox, so the allowed recipients are enforced here, failing closed:
# (a) the published `quote_recipient_email`, without CC; (b) the proposal
# e-mail of a version approved by a human, to the lead of its opportunity with
# the published recipient in CC. Anything else records 1
# `quote_email.recipient_refused` (no address in the payload) and raises before
# any message exists.
class ScanSolo::Quote::EmailThread
  RECIPIENT_REFUSED_EVENT = 'quote_email.recipient_refused'.freeze

  def self.open!(inbox:, recipient:, subject:, marker:)
    contact_inbox = ContactInboxWithContactBuilder.new(
      inbox: inbox, source_id: recipient,
      contact_attributes: { name: I18n.t('scan_solo.quote.email.recipient_contact_name'), email: recipient }
    ).perform

    ConversationBuilder.new(
      params: ActionController::Parameters.new(additional_attributes: { mail_subject: subject, scansolo_thread: marker }),
      contact_inbox: contact_inbox
    ).perform
  end

  # rubocop:disable Metrics/ParameterLists
  def self.post!(conversation:, recipient:, email:, cc: [], attachments: [], additional_attributes: {})
    # rubocop:enable Metrics/ParameterLists
    raise CustomExceptions::ScanSolo::DeliveryInsideTransaction if ActiveRecord::Base.connection.current_transaction.joinable?

    ensure_recipient_allowed!(conversation, recipient, cc, additional_attributes)

    content_attributes = { to_emails: [recipient], email: { html_content: { reply: email.html } } }
    content_attributes[:cc_emails] = cc if cc.present?
    message = conversation.messages.new(
      account_id: conversation.account_id, inbox_id: conversation.inbox_id, message_type: :outgoing, content: email.text,
      content_attributes: content_attributes, additional_attributes: additional_attributes
    )
    attachments.each { |blob| message.attachments.new(account_id: conversation.account_id, file_type: :file, file: blob) }
    message.save!
    message
  end

  class << self
    private

    def ensure_recipient_allowed!(conversation, recipient, cc, additional_attributes)
      published = ScanSolo::AiAgentConfig.published_for(conversation.account)&.quote_recipient_email
      return if published.present? && [[published, []], [approved_proposal_recipient(additional_attributes), [published]]].include?([recipient, cc])

      ScanSolo::AuditLogger.record!(
        subject: conversation, event_type: RECIPIENT_REFUSED_EVENT, correlation_id: SecureRandom.uuid,
        payload: { origin: additional_attributes['scansolo_origin'] }
      )
      raise CustomExceptions::ScanSolo::RecipientNotAllowed
    end

    # The lead e-mail of an approved proposal version, or false for any other message.
    def approved_proposal_recipient(additional_attributes)
      return false unless additional_attributes['scansolo_origin'] == ScanSolo::Proposal::DeliveryService::ORIGIN

      version = ScanSolo::ProposalVersion.find_by(id: additional_attributes['scansolo_proposal_version_id'])
      version&.approved_at.present? && version.proposal.opportunity.contact.email
    end
  end
end
