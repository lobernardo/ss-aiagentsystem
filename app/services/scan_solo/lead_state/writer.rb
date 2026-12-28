# Sole writer of ScanSolo::LeadState / ScanSolo::LeadStateEvent rows
# (RF-06, RF-07, RF-14, RF-21, RF-23, RF-24, RNF-06; proposta-template-local
# RF-27, RF-36, RF-37, RF-39). Every operation locks
# the state row and saves it once, inside the caller's transaction; each
# change of value, status, intent or next action appends exactly one
# history event, and events are only ever created -- never updated or
# removed.
class ScanSolo::LeadState::Writer
  # RF-07, RF-27: `inferido` and `nao_informado` never replace `confirmado`,
  # and `inferido` never replaces `nao_informado`; every other transition applies.
  REFUSED_STATUSES = {
    'confirmado' => %w[inferido nao_informado],
    'nao_informado' => %w[inferido]
  }.freeze
  ANSWERED_STATUSES = %w[confirmado inferido].freeze
  KEPT_OUTCOMES = { 'confirmado' => :kept_confirmed, 'nao_informado' => :kept_not_informed }.freeze

  def self.applicable?(current_status:, new_status:)
    REFUSED_STATUSES.fetch(current_status, []).exclude?(new_status)
  end

  def initialize(lead_state:)
    @lead_state = lead_state
  end

  # Correção de loops RF-02: the field already carries a value of the lead
  # (`nao_informado` holds only their words, never a value).
  def answered?(key)
    ANSWERED_STATUSES.include?(lead_state.fields.dig(key, 'status'))
  end

  # `status` is `confirmado`, `inferido` or `nao_informado` (the lead's own
  # words), as enforced by the calling action schema; extractions are always
  # `inferido`. A refused write changes nothing and records no event.
  def apply_field!(key:, value:, status:, source_message_id:, source_attachment_id: nil)
    raise ArgumentError, "unknown lead state field: #{key}" unless ScanSolo::Qualification::FieldResolver::CATALOG_KEYS.include?(key)

    value = value.to_s.strip
    return :ignored if value.blank?

    lead_state.lock!
    current = lead_state.fields.fetch(key, {})
    previous_status = current['status'] || 'faltante'
    return KEPT_OUTCOMES.fetch(previous_status) unless self.class.applicable?(current_status: previous_status, new_status: status)
    return :unchanged if current['value'] == value && previous_status == status

    write_field!(key, current, 'value' => value, 'status' => status, 'source_message_id' => source_message_id,
                               'source_attachment_id' => source_attachment_id)
    :applied
  end

  def set_intent!(intent:, source_message_id:)
    lead_state.lock!
    previous = lead_state.intent
    return :unchanged if previous == intent

    lead_state.update!(intent: intent)
    lead_state.events.create!(subject: 'intent', previous_value: previous, new_value: intent, source_message_id: source_message_id)
    :applied
  end

  # A nil source_message_id only comes from the RF-01a backfill or an
  # operator clearing a residual next action (value nil).
  def record_next_action!(value:, source_message_id:)
    lead_state.lock!
    previous = lead_state.next_action
    lead_state.update!(next_action: value, next_action_recorded_at: Time.current, next_action_source_message_id: source_message_id)
    lead_state.events.create!(subject: 'next_action', previous_value: previous, new_value: value, source_message_id: source_message_id)
    :applied
  end

  # CT-01 has no history subject for authorizations: the list itself is the
  # record, with one entry per action.
  def authorize_action!(action:, source_message_id:)
    raise ArgumentError, "invalid authorized action: #{action}" unless ScanSolo::LeadState::NEXT_ACTIONS.include?(action)

    lead_state.lock!
    return :unchanged if lead_state.authorized_actions.any? { |entry| entry['action'] == action }

    lead_state.update!(
      authorized_actions: lead_state.authorized_actions + [
        { 'action' => action, 'source_message_id' => source_message_id, 'recorded_at' => Time.current.iso8601(6) }
      ]
    )
    :applied
  end

  # Symmetric to authorize_action!: an operator removes an authorization the
  # customer never gave (e.g. left by a wrong handoff); the caller audits it.
  def revoke_action!(action:)
    raise ArgumentError, "invalid authorized action: #{action}" unless ScanSolo::LeadState::NEXT_ACTIONS.include?(action)

    lead_state.lock!
    return :unchanged if lead_state.authorized_actions.none? { |entry| entry['action'] == action }

    lead_state.update!(authorized_actions: lead_state.authorized_actions.reject { |entry| entry['action'] == action })
    :applied
  end

  # RF-36: the system records the one-time bulk collection offer when the turn
  # that carried the instruction is sent; later calls keep the first instant.
  def record_collection_offer!(at:, source_message_id:)
    lead_state.lock!
    return :unchanged if lead_state.collection_offered_at.present?

    lead_state.update!(collection_offered_at: at)
    lead_state.events.create!(subject: 'collection_mode', key: 'collection_offered_at', new_value: at.iso8601(6),
                              source_message_id: source_message_id)
    :applied
  end

  # RF-37: the lead's choice is recorded once, and only after the offer.
  def set_collection_mode!(mode:, source_message_id:)
    raise ArgumentError, "invalid collection mode: #{mode}" unless ScanSolo::LeadState::COLLECTION_MODES.include?(mode)

    lead_state.lock!
    return :ignored if lead_state.collection_offered_at.nil? || lead_state.collection_mode.present?

    lead_state.update!(collection_mode: mode)
    lead_state.events.create!(subject: 'collection_mode', key: 'collection_mode', new_value: mode, source_message_id: source_message_id)
    :applied
  end

  # RF-21: qualification completes once and never reopens.
  def complete!(at:)
    lead_state.lock!
    if lead_state.concluida?
      lead_state.errors.add(:qualification_status, 'already concluida')
      raise ActiveRecord::RecordInvalid, lead_state
    end

    lead_state.update!(qualification_status: :concluida, qualification_completed_at: at)
  end

  private

  attr_reader :lead_state

  def write_field!(key, current, entry)
    lead_state.fields = lead_state.fields.merge(key => entry.merge('updated_at' => Time.current.iso8601(6)))
    lead_state.save!
    lead_state.events.create!(subject: 'field', key: key, previous_value: current['value'], previous_status: current['status'] || 'faltante',
                              new_value: entry['value'], new_status: entry['status'], source_message_id: entry['source_message_id'],
                              source_attachment_id: entry['source_attachment_id'])
    # RF-14 (b): a changed field may open the update window of a sent quote request, only once committed.
    opportunity = lead_state.opportunity
    ActiveRecord.after_all_transactions_commit { ScanSolo::Quote::UpdateScheduler.call(opportunity: opportunity) }
  end
end
