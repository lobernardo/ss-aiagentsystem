# Sends the model's approved final response only through native Chatwoot
# outbound messaging — the same `conversation.messages.create!` path human
# replies use, never a parallel send mechanism (RF-43). The outbound message
# and the turn's evidence update happen inside one transaction so the
# persisted usage/evidence record and the delivered message content can
# never diverge (RF-43's "persisted content is identical to what was sent").
# Called from inside ScanSolo::AiTurn::AttemptRunner's savepoint, so
# action_evidence (already executed by the time this runs, RF-44) commits or
# rolls back atomically with the send. The message is tagged
# `scansolo_origin: 'ai'` so the listener never treats it as a human reply
# (RF-18).
#
# proposta-template-local RF-35, RF-36: the evidence keeps the `asked_fields`
# of the reply actually sent in `context_snapshot`, and a turn whose prompt
# carried the bulk offer instruction records `collection_offered_at` through
# ScanSolo::LeadState::Writer in the same transaction, whatever the model
# output -- an unsent reply records nothing, nor does one whose offer was
# replaced by the commercial contact text (`offer_sent: false`).
class ScanSolo::AiTurn::ResponseSender
  # rubocop:disable Metrics/ParameterLists
  def self.call(message:, config:, result:, turn:, action_evidence: [], offer_sent: true)
    new(message: message, config: config, result: result, turn: turn, action_evidence: action_evidence, offer_sent: offer_sent).call
  end

  def initialize(message:, config:, result:, turn:, action_evidence: [], offer_sent: true)
    @message = message
    @config = config
    @result = result
    @turn = turn
    @action_evidence = action_evidence
    @offer_sent = offer_sent
  end
  # rubocop:enable Metrics/ParameterLists

  def call
    ActiveRecord::Base.transaction do
      outbound = create_outbound_message
      record_evidence!(outbound)
      outbound
    end
  end

  private

  attr_reader :message, :config, :result, :turn, :action_evidence, :offer_sent

  def create_outbound_message
    conversation = message.conversation

    conversation.messages.create!(
      account_id: conversation.account_id,
      inbox_id: conversation.inbox_id,
      message_type: :outgoing,
      content: result.content,
      sender: agent_bot,
      additional_attributes: { 'scansolo_origin' => 'ai' }
    )
  end

  def record_evidence!(outbound)
    turn.update!(
      invocation_status: :succeeded,
      model_provider: result.provider,
      model_reference: result.model,
      input_tokens: result.input_tokens,
      output_tokens: result.output_tokens,
      latency_ms: result.latency_ms,
      action_evidence: action_evidence,
      response_message_id: outbound.id,
      context_snapshot: turn.context_snapshot.merge('asked_fields' => Array(result.asked_fields))
    )
    record_collection_offer! if offer_sent && turn.context_snapshot['collection_offer_instructed']
  end

  def record_collection_offer!
    opportunity = ScanSolo::PipelineOpportunity.find_by(conversation_id: message.conversation_id)
    ScanSolo::LeadState::Writer.new(lead_state: opportunity.lead_state).record_collection_offer!(at: Time.current, source_message_id: turn.message_id)
  end

  def agent_bot
    AgentBot.find_or_create_by!(account: message.account, name: config.name.presence || 'ScanSolo AI Agent')
  end
end
