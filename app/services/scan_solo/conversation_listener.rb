# Canonical subscription to the native Dispatcher/AsyncDispatcher seam
# (RF-96, CT-09). It is registered globally, so ScanSolo::Eligibility (flag +
# published inbox allowlist + no active bot, RF-01/RF-02) is classified once
# here, before any write or enqueue -- accounts and inboxes outside ScanSolo
# see zero footprint.
#
# Incoming: bootstraps the conversation's opportunity (RF-22); the creating
# message keeps it in novo_lead, later ones refresh the interaction time and
# apply the Novo Lead -> Em Contato rule (RF-23) and then interrupt the
# pending cadence attempt (RF-43, ScanSolo::Cadence::ReplyInterruptionService)
# before and independently of the AI turn; the deterministic opt-out
# keyword check runs independently of the AI turn (RF-16 (b)); then the AI
# turn job is enqueued, and a message with an attachment or a map URL opens
# the quote request update window (RF-14 (b), ScanSolo::Quote::UpdateScheduler).
#
# Outgoing: a manual, non-private reply by a User that ScanSolo did not
# originate (no `scansolo_origin`) is an implicit takeover (RF-18).
# Assignment changes only create activity messages, so they never get here.
#
# Delivery (CT-09): a cadence/proposal/manual-lead template message, the
# proposal e-mail, the proposal WhatsApp notice, the quote request/update
# e-mail (RF-18 case B) or the AI reply (correção de loops RF-08) ScanSolo
# created is reconciled on creation and on every native update (status, `source_id`) by
# ScanSolo::Messaging::DeliveryReconciler (RF-27, RF-41, RF-13). This runs
# ahead of the eligibility gate -- the evidence of a message already sent
# must be recorded even if the inbox left the allowlist meanwhile -- and is
# keyed on the `scansolo_origin` marker, so other messages cost no query.
#
# Quote reply (RF-16, RF-17): an incoming e-mail of the published quote inbox
# is routed to ScanSolo::QuoteReplyJob, also ahead of the eligibility gate --
# that inbox is never allowlisted, so it never gets an opportunity, turn,
# enrollment or takeover. Messages outside an e-mail inbox cost no query.
#
# The listener delegates every write to services and holds no AI logic.
class ScanSolo::ConversationListener < BaseListener
  IMPLICIT_TAKEOVER_REASON = 'Resposta humana na conversa'.freeze
  LEAD_ATTACHMENT_TYPES = %i[image audio video file location].freeze
  TEMPLATE_ORIGINS = %w[cadence proposal manual_lead proposal_email proposal_notice quote_request_email quote_request_update ai].freeze

  def message_created(event)
    message = event.data[:message]
    reconcile_delivery(message)
    route_quote_reply(message)
    return unless message.incoming? || message.outgoing?
    return unless ScanSolo::Eligibility.for_message(message).eligible?

    message.incoming? ? handle_incoming(message) : handle_outgoing(message)
  end

  def message_updated(event)
    reconcile_delivery(event.data[:message])
  end

  private

  def reconcile_delivery(message)
    return unless message.outgoing? && TEMPLATE_ORIGINS.include?(message.additional_attributes.to_h['scansolo_origin'])

    ScanSolo::Messaging::DeliveryReconciler.call(message: message)
  end

  def route_quote_reply(message)
    return unless message.incoming? && message.inbox.email? && message.account.scansolo_enabled?
    return unless ScanSolo::AiAgentConfig.published_for(message.account)&.quote_inbox_id == message.inbox_id

    ScanSolo::QuoteReplyJob.perform_later(message.id)
  end

  def handle_incoming(message)
    bootstrap = ScanSolo::Pipeline::OpportunityBootstrapService.call(message: message)
    unless bootstrap.created?
      bootstrap.opportunity.record_customer_interaction!(at: message.created_at)
      ScanSolo::Pipeline::InboundMessageTransitionRule.call(message: message)
      ScanSolo::Cadence::ReplyInterruptionService.call(opportunity: bootstrap.opportunity, message: message)
    end

    keywords = ScanSolo::AiAgentConfig.published_for(message.account).opt_out_keywords
    if ScanSolo::OptOut::KeywordMatcher.match?(message.content, keywords)
      ScanSolo::OptOut::MarkService.call(contact: message.conversation.contact, source: 'keyword')
    end

    schedule_quote_update(bootstrap.opportunity, message)
    ScanSolo::AiTurnJob.perform_later(message.id)
  end

  # RF-14 (b): a new attachment, location or map URL never goes through the
  # lead state Writer, so it opens the update window here.
  def schedule_quote_update(opportunity, message)
    reader = ScanSolo::AiTurn::AttachmentReader
    return unless message.attachments.exists?(file_type: LEAD_ATTACHMENT_TYPES) || reader.urls(message.content).grep(reader::MAP_URL_PATTERN).any?

    ScanSolo::Quote::UpdateScheduler.call(opportunity: opportunity)
  end

  def handle_outgoing(message)
    return if message.private?
    return unless message.sender.is_a?(User)
    return if message.additional_attributes.to_h['scansolo_origin'].present?

    ScanSolo::Handoff::TakeoverService.call(
      conversation: message.conversation, reason: IMPLICIT_TAKEOVER_REASON, actor: message.sender, trigger: 'human_reply'
    )
  end
end
