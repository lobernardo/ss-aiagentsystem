# One attempt of a guarded AI turn (lead state RF-05, RF-11a), called by
# ScanSolo::AiTurn::TurnOrchestrator under the ConversationExtension row lock
# after the pre-send recheck. Everything runs in a savepoint, in order:
# 1. the current message's attachment/link extractions (`pending_updates`)
#    are written as `inferido` through ScanSolo::LeadState::Writer (RF-18,
#    RF-19), before any action and the reply;
# 2. the model-requested actions run exclusively through
#    ScanSolo::Actions::Registry (RF-12, RF-13), each keyed by the turn
#    correlation id and its position; the conversation/opportunity ids come
#    from the turn, never from the model. An action that was not offered to
#    the model, is unregistered or fails schema validation raises;
# 3. ScanSolo::LeadState::CompletionService concludes the qualification when
#    every required field is now `confirmado` (RF-21); the model wrote its
#    reply before knowing its fields conclude it and may still ask something
#    (blocked as `qualification_closed`, the turn ending with 0 messages), so
#    the concluding attempt replaces it with the standard completion reply --
#    an intent, never "sent": the quote e-mail only goes after the commit;
#    then the commercial requests (escalação comercial RF-13/RF-14/RF-19 +
#    escalação filtrada RF-13): a negotiation (`lead_state_update` with
#    `negotiation_requested` or `escalate_to_commercial` with reason
#    `negociacao`, the reason read from the model's params since a refused
#    action result carries none), or a proposal doubt (`escalate_to_commercial`
#    with `duvida_proposta`) in `qualificado`, on an opportunity in
#    EscalationGate::QUALIFIED_STAGES runs ScanSolo::Negotiation::RequestService
#    (stage move regardless of the gate). With a published number a
#    negotiation always goes through ScanSolo::Commercial::EscalationService
#    (eligibility gate, 1 decision per turn); without one, the standard
#    negotiation reply when RequestService ran;
# 4. the turn's commercial decision, read from its `correlation_id` audits,
#    picks the reply (escalação filtrada RF-01..RF-05, RF-08; correção de
#    loops RF-04..RF-06):
#    - approved -> the escalation reply (link + published
#      `quote_recipient_email`), or the `human_request` one when the gate
#      approved it before `qualificado`;
#    - `etapa_nao_qualificada` -> `quote_pending` when this attempt just
#      concluded the qualification; for a price, deadline or negotiation
#      request, the fixed e-mail-first text asking the next required field(s),
#      at most once per conversation, unless the model reply already carries
#      the published e-mail and asks; otherwise the model reply. A model reply
#      announcing the refused contact never goes out: a complete fixed text
#      replaces it;
#    - `orcamento_nao_enviado` -> `quote_pending` (over the completion reply);
#      `primeiro_pedido_email` -> `quote_sent`;
#    - no decision -> the model reply; an "é uma IA?" question whose reply
#      announces the contact gets the `human_request` text, in any stage.
#    - a doubt the knowledge base does not answer, alone in the turn and with
#      no conclusion (ScanSolo::Commercial::ContactShare) -> the fixed text
#      with Artur's contact, once per opportunity, plus 1 required field when
#      the collection already started; information only, never an escalation.
#    Then the commercial link (ScanSolo::Commercial::WhatsappLink, published
#    number only) replaces the first placeholder only when this attempt
#    escalated; every other placeholder is dropped (RF-06, RF-07);
# 5. ScanSolo::AiTurn::OutputValidator checks the reply against the reloaded
#    lead state projection and the model's `asked_fields` (RF-11, RF-12,
#    RF-22), the commercial link (always given with a published number), the
#    approved escalation (RF-09) and the allowed phones (RF-07). A blocked
#    reply rolls the savepoint back -- 0 changes of the attempt persist, the
#    escalation mark included -- and returns the violation. The attempt whose
#    actions recorded `em_bloco` for this message is the bulk start, so every
#    relevant pending field must be asked (proposta-template-local RF-38 c);
# 6. an approved reply is sent through ScanSolo::AiTurn::ResponseSender.
# An exception propagates, so the caller rolls the whole turn back.
#
# The fallback attempt (`fallback: true`), run by the orchestrator once the
# model's replies were blocked, keeps the model's actions and replaces its
# reply with a fixed one built from the updated lead state, so the customer
# always gets an answer: the completion reply when the attempt concludes, a
# notice that new data goes with the request once concluded, the next
# required field of a budget intent (every relevant pending key on the turn
# that starts `em_bloco`, every missing required one on its next turns), never
# a complementary one, else a generic question. A repeatable fixed text equal
# to the last public message is replaced by its variant (correção de loops
# RF-03, RF-07).
class ScanSolo::AiTurn::AttemptRunner # rubocop:disable Metrics/ClassLength
  Result = Struct.new(:status, :violation, keyword_init: true)

  TURN_SCOPED_PARAMS = ScanSolo::AiTurn::PromptBuilder::TURN_SCOPED_PARAMS
  QUALIFIED_STAGES = ScanSolo::Commercial::EscalationGate::QUALIFIED_STAGES
  PLACEHOLDER = ScanSolo::Commercial::WhatsappLink::PLACEHOLDER
  CONTACT_SHARE = ScanSolo::Commercial::ContactShare
  HUMAN_REQUEST = ScanSolo::Commercial::EscalationService::HUMAN_REQUEST
  EMAIL_FIRST_REASONS = %w[assunto_orcamento negociacao duvida_proposta].freeze
  LEAD_STATE_LABELS = ScanSolo::AiTurn::LeadStatePrompt::CATALOG_LABELS

  # rubocop:disable Metrics/ParameterLists
  def self.call(turn:, message:, config:, result:, opportunity:, pending_updates:, fallback: false)
    new(turn: turn, message: message, config: config, result: result, opportunity: opportunity, pending_updates: pending_updates,
        fallback: fallback).call
  end

  def initialize(turn:, message:, config:, result:, opportunity:, pending_updates:, fallback: false)
    @turn = turn
    @message = message
    @config = config
    @result = result
    @opportunity = opportunity
    @pending_updates = pending_updates
    @fallback = fallback
  end
  # rubocop:enable Metrics/ParameterLists

  def call
    outcome = nil

    ActiveRecord::Base.transaction(requires_new: true) do
      apply_pending_updates! if opportunity
      evidence = execute_actions
      build_reply!(evidence)

      validation = validate_reply
      if validation[:blocked]
        outcome = Result.new(status: :blocked, violation: validation[:violation])
        raise ActiveRecord::Rollback
      end

      ScanSolo::AiTurn::ResponseSender.call(message: message, config: config, result: result, turn: turn, action_evidence: evidence,
                                            offer_sent: !@contact_share_reply)
      outcome = Result.new(status: :sent)
    end

    outcome
  end

  private

  attr_reader :turn, :message, :config, :result, :opportunity, :pending_updates, :fallback

  def apply_pending_updates!
    writer = ScanSolo::LeadState::Writer.new(lead_state: opportunity.lead_state)
    pending_updates.each do |update|
      writer.apply_field!(key: update[:key], value: update[:value], status: 'inferido', source_message_id: message.id,
                          source_attachment_id: update[:source_attachment_id])
    end
  end

  def execute_actions
    offered = turn.guardrail_outcome['allowed_actions']

    result.actions.each_with_index.map do |action, index|
      action_id = action['action_id'].to_s
      raise ScanSolo::Actions::Executor::UnregisteredActionError, action_id unless offered.include?(action_id)

      outcome = ScanSolo::Actions::Registry.call(
        action_id: action_id, params: action_params(action_id, action['params']), turn: turn,
        correlation_id: turn.correlation_id, idempotency_key: "#{turn.correlation_id}:#{index}:#{action_id}"
      )
      side_effect = outcome.side_effect_result
      { action_id: action_id, index: index, execution_id: outcome.execution.id,
        result: side_effect.is_a?(Hash) ? side_effect : side_effect.class.name }
    end
  end

  def build_reply!(evidence)
    concluded = opportunity.present? && ScanSolo::LeadState::CompletionService.call(opportunity: opportunity, turn: turn)
    if concluded
      reply_completion!
    elsif fallback
      reply_fallback!
    end
    if opportunity
      handle_commercial_request!(evidence)
      apply_commercial_outcome!(concluded, evidence)
      reply_contact_share! if contact_share_due?(concluded, evidence)
    end
    resolve_commercial_link!
  end

  def handle_commercial_request!(evidence)
    stage = opportunity.reload.stage
    reason = commercial_request_reason(evidence, stage)
    return unless reason

    number_published = config.commercial_whatsapp_number.present?
    requested = QUALIFIED_STAGES.include?(stage)
    if requested
      ScanSolo::Negotiation::RequestService.call(opportunity: opportunity, turn: turn, message: message,
                                                 escalation_reason: number_published ? reason : nil)
    end

    if number_published
      escalate_negotiation! if reason == 'negociacao'
    elsif requested
      replace_reply!(I18n.t('scan_solo.negotiation.standard_reply'))
    end
  end

  # Goes through the gate even outside QUALIFIED_STAGES, so a negotiation
  # signalled only by `lead_state_update` records the turn's refusal; the
  # escalation reply follows only an approved decision (apply_commercial_outcome!).
  def escalate_negotiation!
    ScanSolo::Commercial::EscalationService.call(opportunity: opportunity, reason: 'negociacao', turn: turn)
  end

  def commercial_request_reason(evidence, stage)
    return 'negociacao' if negotiation_requested?(evidence)

    'duvida_proposta' if model_escalation_reasons.include?('duvida_proposta') && stage == 'qualificado'
  end

  def negotiation_requested?(evidence)
    model_escalation_reasons.include?('negociacao') ||
      evidence.any? { |item| item in { action_id: 'lead_state_update', result: { negotiation_requested: true } } }
  end

  # Read from the model's params: a refused action result carries no reason (CT-01).
  def model_escalation_reasons
    result.actions.filter_map do |action|
      action['params'].to_h.stringify_keys['reason'] if action['action_id'].to_s == 'escalate_to_commercial'
    end
  end

  def apply_commercial_outcome!(concluded, evidence)
    email = config.quote_recipient_email

    case turn_commercial_decision
    when 'approved'
      reply_approved!(email)
    when 'etapa_nao_qualificada'
      concluded ? reply_quote_pending!(email) : reply_before_qualified!(email, evidence)
    when 'orcamento_nao_enviado'
      reply_quote_pending!(email)
    when 'primeiro_pedido_email'
      replace_reply!(I18n.t('scan_solo.commercial.email_first.quote_sent', email: email))
    when nil
      reply_identity_question!
    end
  end

  # 'approved', a CT-01 refusal symbol or nil (no commercial request this turn).
  def turn_commercial_decision
    return 'approved' if escalation_event

    turn_commercial_event(ScanSolo::Commercial::EscalationService::REFUSED_EVENT)&.payload&.dig('refusal')
  end

  def escalation_event
    turn_commercial_event(ScanSolo::Commercial::EscalationService::EVENT)
  end

  def turn_commercial_event(event_type)
    ScanSolo::AuditEvent.find_by(subject: opportunity, correlation_id: turn.correlation_id, event_type: event_type)
  end

  def escalated_in_attempt?
    opportunity.present? && turn_commercial_decision == 'approved'
  end

  # The stage is the one the gate decided on: this attempt may have concluded
  # the qualification after approving a request for a person. The link goes in
  # already built, so the text can be compared with the last message sent.
  def reply_approved!(email)
    if QUALIFIED_STAGES.include?(escalation_event.payload['stage'])
      replace_reply!(I18n.t('scan_solo.negotiation.escalation_reply', link: PLACEHOLDER, email: email))
    else
      replace_reply!(unrepeated_text('scan_solo.commercial.human_request.approved', 'scan_solo.commercial.human_request.approved_repeat',
                                     link: commercial_link, email: email))
    end
  end

  # Any other commercial subject, "é uma IA?" or the conclusion keeps its own reply.
  def contact_share_due?(concluded, evidence)
    reasons = model_escalation_reasons
    return false if concluded || reasons.empty? || (reasons - CONTACT_SHARE::REASONS).any?
    return false if turn_commercial_decision || negotiation_requested?(evidence)

    !data_only_answer?(evidence) && !ScanSolo::Commercial::Rules.identity_question?(message.content)
  end

  # The lead only answered the collection ("3 metros", "não sei"): a doubt
  # signalled by mistake keeps the model reply, unless it announces the contact.
  def data_only_answer?(evidence)
    evidence.any? { |item| item[:action_id] == 'qualification_field' } && message.content.to_s.exclude?('?') && !promises_contact?
  end

  def reply_contact_share!
    @contact_share_reply = true
    keys = contact_share_keys
    question = I18n.t('scan_solo.commercial.contact_share.next_question', fields: field_labels(keys)) if keys.any?
    replace_reply!([contact_share_text, question].compact.join("\n\n"), asked_fields: keys)
  end

  def contact_share_text
    return contact_share_repeat_text if CONTACT_SHARE.shared?(opportunity)

    CONTACT_SHARE.record!(opportunity: opportunity, reason: model_escalation_reasons.first, turn: turn)
    key = commercial_link ? 'first' : 'first_email_only'
    I18n.t("scan_solo.commercial.contact_share.#{key}", email: config.quote_recipient_email, link: commercial_link)
  end

  # Compared by prefix: the last message may end with the next question.
  def contact_share_repeat_text
    text = I18n.t('scan_solo.commercial.contact_share.repeat')
    public_replies.order(:id).last&.content.to_s.start_with?(text) ? I18n.t('scan_solo.commercial.contact_share.repeat_again') : text
  end

  # Always 1 field, in every collection mode.
  def contact_share_keys
    lead_state = ScanSolo::LeadState::Projection.call(opportunity: opportunity.reload, config: config)
    return [] unless opportunity.em_qualificacao? || lead_state.collection[:offered_at]

    (lead_state.eligible_keys & lead_state.status[:missing_fields]).first(1)
  end

  def reply_quote_pending!(email)
    replace_reply!(unrepeated_text('scan_solo.commercial.email_first.quote_pending', 'scan_solo.commercial.email_first.quote_pending_repeat',
                                   email: email))
  end

  # Correção de loops RF-06: "é uma IA?" is no commercial request, so the
  # contact its reply announces has no link to go with.
  def reply_identity_question!
    reply_human_request! if promises_contact? && ScanSolo::Commercial::Rules.identity_question?(message.content)
  end

  def reply_human_request!
    replace_reply!(I18n.t('scan_solo.commercial.human_request.first'))
  end

  def reply_before_qualified!(email, evidence)
    return drop_promised_contact! unless email_first_due?(email, evidence)

    keys = email_first_keys(ScanSolo::LeadState::Projection.call(opportunity: opportunity.reload, config: config))
    return if model_reply_email_first?(email, keys)

    content = if keys.any?
                I18n.t('scan_solo.commercial.email_first.before_qualified_ask', email: email, fields: field_labels(keys))
              else
                I18n.t('scan_solo.commercial.email_first.before_qualified', email: email)
              end
    replace_reply!(content, asked_fields: keys)
  end

  # RF-01/RF-02: the model reply stays when it already carries the published
  # e-mail, announces no refused contact and, with a required field missing,
  # asks something.
  def model_reply_email_first?(email, keys)
    return false if fallback || promises_contact?

    result.content.to_s.include?(email) && (keys.empty? || result.asked_fields.present?)
  end

  # Correção de loops RF-04: only a price, deadline or negotiation request, and
  # once per conversation (`before_qualified` is the prefix of
  # `before_qualified_ask`). The turn that offers the data list keeps the
  # model's offer, which ResponseSender records as made.
  def email_first_due?(email, evidence)
    return false if turn.context_snapshot['collection_offer_instructed'] && !fallback
    return false unless negotiation_requested?(evidence) || model_escalation_reasons.intersect?(EMAIL_FIRST_REASONS)

    text = I18n.t('scan_solo.commercial.email_first.before_qualified', email: email)
    public_replies.where('content LIKE ?', "#{Message.sanitize_sql_like(text)}%").none?
  end

  # The refused request gets no link, so a model reply announcing it would go
  # out unfinished.
  def drop_promised_contact!
    return unless promises_contact?

    model_escalation_reasons.include?(HUMAN_REQUEST) ? reply_human_request! : reply_fallback!
  end

  def promises_contact?
    result.content.to_s.include?(PLACEHOLDER)
  end

  def replace_reply!(content, asked_fields: [])
    @result = result.dup.tap do |reply|
      reply.content = content
      reply.asked_fields = asked_fields
    end
  end

  # Correção de loops RF-07: the variant when the last public message is this same text.
  def unrepeated_text(key, repeat_key, **)
    text = I18n.t(key, **)
    text == public_replies.order(:id).last&.content ? I18n.t(repeat_key, **) : text
  end

  def public_replies
    message.conversation.messages.outgoing.where(private: false)
  end

  def commercial_link
    return unless opportunity

    @commercial_link ||= ScanSolo::Commercial::WhatsappLink.build(config: config, opportunity: opportunity)
  end

  # RF-06/RF-07: the link only goes in when this attempt escalated.
  def resolve_commercial_link!
    content = result.content.to_s
    content = if commercial_link && escalated_in_attempt?
                content.sub(PLACEHOLDER) { commercial_link }.gsub(PLACEHOLDER, '')
              else
                content.gsub(PLACEHOLDER, '')
              end
    @result = result.dup.tap { |reply| reply.content = content }
  end

  def reply_completion!
    replace_reply!(I18n.t('scan_solo.qualification.completed_reply'))
  end

  def reply_fallback!
    lead_state = ScanSolo::LeadState::Projection.call(opportunity: opportunity.reload, config: config) if opportunity
    keys = fallback_keys(lead_state)
    key = if lead_state&.qualification&.fetch(:status) == 'concluida'
            'concluded'
          else
            keys.any? ? 'ask' : 'generic'
          end
    content = unrepeated_text("scan_solo.qualification.fallback_reply.#{key}", "scan_solo.qualification.fallback_reply.#{key}_repeat",
                              fields: field_labels(keys))
    replace_reply!(content, asked_fields: keys)
  end

  def fallback_keys(lead_state)
    return [] unless ScanSolo::AiTurn::ContextAssembler::BUDGET_INTENTS.include?(lead_state&.intent)

    email_first_keys(lead_state)
  end

  def email_first_keys(lead_state)
    return [] unless lead_state&.qualification&.fetch(:status) == 'em_andamento'

    bulk = lead_state.collection[:mode] == 'em_bloco'
    return lead_state.relevant_pending_keys if bulk && lead_state.collection[:mode_source_message_id] == message.id

    required = lead_state.eligible_keys & lead_state.status[:missing_fields]
    bulk ? required : required.first(1)
  end

  def field_labels(keys)
    keys.map { |key| LEAD_STATE_LABELS.fetch(key) }.join(', ')
  end

  def action_params(action_id, params)
    scoped_ids = { 'conversation_id' => message.conversation_id, 'opportunity_id' => opportunity&.id }
    declared = ScanSolo::Actions::Registry.handler_for(action_id)::SCHEMA['properties'].keys

    params.to_h.stringify_keys.except(*TURN_SCOPED_PARAMS).merge(scoped_ids.slice(*declared))
  end

  def validate_reply
    lead_state = ScanSolo::LeadState::Projection.call(opportunity: opportunity.reload, config: config) if opportunity
    ScanSolo::AiTurn::OutputValidator.call(content: result.content, restricted_information: config.restricted_information,
                                           asked_fields: result.asked_fields, lead_state: lead_state,
                                           bulk_started: !@contact_share_reply && lead_state.present? &&
                                                         lead_state.collection[:mode_source_message_id] == message.id,
                                           commercial_link: commercial_link, escalation_approved: @contact_share_reply || escalated_in_attempt?,
                                           allowed_phone_numbers: allowed_phone_numbers)
  end

  def allowed_phone_numbers
    [config.commercial_whatsapp_number, message.conversation.contact.phone_number,
     opportunity&.lead_state&.fields.to_h.dig('telefone', 'value')].compact_blank
  end
end
