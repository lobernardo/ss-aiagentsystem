# Blocks an outbound message that states a transactional claim (price,
# delivery status, proposal-send confirmation) unless that claim was
# produced by a deterministic registered action/service result for this
# turn (RF-41) — the primary anti-hallucination boundary before send, a
# hard block rather than a warning. validated_claims is the caller-supplied
# record of which claim types this specific turn's action layer actually
# produced (e.g. a validated proposal.generate/proposal.send result); no
# claim type is ever considered validated by default.
#
# RF-06: any entry of the published config's `restricted_information` found
# in the output (case-insensitively) blocks it as well.
#
# Escalação comercial RF-07/RF-08, right after it and in this order:
# - `internal_name`: the internal commercial contact name
#   (ScanSolo::Commercial::Rules.internal_name?);
# - `unpublished_contact`: with every `commercial_link` occurrence removed,
#   the output still has a `wa.me/`/`api.whatsapp.com` link, or a phone
#   (E.164, or Brazilian with DDD, with or without separators) whose
#   normalized digits are not in `allowed_phone_numbers` (the published
#   number and the lead's own phones). The lookarounds keep CNPJ, CPF, CEP,
#   values, dates and proposal numbers out of the phone candidates;
# - `commercial_link_not_allowed` (escalação filtrada RF-09/RF-05/CT-03): the
#   published `commercial_link` is in the output while the attempt has no
#   escalation approved by the gate (`escalation_approved`), or it appears
#   more than once with an approved escalation (exactly 1 link per reply).
# All three regenerate once, like the lead state violations below.
#
# Lead state (RF-11, RF-12, RF-17, RF-22, RNF-02): given the projection of
# the state already changed by this attempt (ScanSolo::LeadState::Projection)
# and the model's `asked_fields`, after the checks above, in order:
# - `qualification_closed`: the qualification is `concluida` and a field is asked;
# - `question_limit`: more than 2 fields are asked;
# - `confirmed_field_question`: a `confirmado` key is asked, or a sentence
#   ending in "?" contains, as a token sequence after FieldResolver
#   normalization, the label or an alias with 2+ tokens of a `confirmado`
#   field (1-token spellings are not detected lexically, decision M5);
# - `field_not_missing`: an asked key is outside the catalog or not `faltante`.
# These four are the ones the turn regenerates once (RF-11a). Pure: no
# writes, LLM or HTTP.
#
# Bulk collection (proposta-template-local RF-38): with `collection_mode`
# `em_bloco` and the qualification `em_andamento`, `question_limit` is
# replaced by `bulk_out_of_scope` (an asked key outside the relevant pending
# keys) and, on the turn that recorded `em_bloco` (`bulk_started`),
# `bulk_incomplete` (a relevant pending key not asked). Both regenerate too;
# `confirmed_field_question` and `field_not_missing` apply in every mode.
class ScanSolo::AiTurn::OutputValidator
  # Correção de loops RF-04/RNF-03: a percentage discount is a price claim too.
  PRICE_PATTERN = /r\$\s?\d|\b\d+([.,]\d{2})?\s?reais\b|\d\s?%\s(de\s)?desconto|desconto\sde\s\d/i
  PROPOSAL_SENT_PATTERN = /proposta (foi )?enviada|enviei a proposta/i
  DELIVERY_STATUS_PATTERN = /pedido entregue|entrega confirmada|status da entrega/i

  CLAIM_PATTERNS = {
    price: PRICE_PATTERN,
    proposal_sent: PROPOSAL_SENT_PATTERN,
    delivery_status: DELIVERY_STATUS_PATTERN
  }.freeze

  WHATSAPP_LINK_PATTERN = %r{wa\.me/|api\.whatsapp\.com}i
  PHONE_PATTERN = %r{\+\d{10,15}|(?<![\d./])(?:\+?55[\s-]?)?\(?\d{2}\)?[\s-]?9?\d{4}[\s-]?\d{4}(?![\d/]|[.,]\d)}

  REGENERABLE_VIOLATIONS = %i[
    confirmed_field_question question_limit field_not_missing qualification_closed bulk_out_of_scope bulk_incomplete
    internal_name unpublished_contact commercial_link_not_allowed
  ].freeze
  QUESTION_LIMIT = 2

  # rubocop:disable Metrics/ParameterLists
  def self.call(content:, validated_claims: {}, restricted_information: [], asked_fields: [], lead_state: nil, bulk_started: false,
                commercial_link: nil, allowed_phone_numbers: [], escalation_approved: false)
    new(content: content, validated_claims: validated_claims, restricted_information: restricted_information, asked_fields: asked_fields,
        lead_state: lead_state, bulk_started: bulk_started, commercial_link: commercial_link,
        allowed_phone_numbers: allowed_phone_numbers, escalation_approved: escalation_approved).call
  end

  def initialize(content:, validated_claims: {}, restricted_information: [], asked_fields: [], lead_state: nil, bulk_started: false,
                 commercial_link: nil, allowed_phone_numbers: [], escalation_approved: false)
    @content = content.to_s
    @commercial_link = commercial_link
    @escalation_approved = escalation_approved
    @allowed_phone_numbers = Array(allowed_phone_numbers).compact_blank
    @validated_claims = validated_claims
    @restricted_information = Array(restricted_information).compact_blank
    @asked_fields = asked_fields
    @lead_state = lead_state
    @bulk_started = bulk_started
  end
  # rubocop:enable Metrics/ParameterLists

  def call
    violation = detect_violation
    { blocked: violation.present?, violation: violation }
  end

  private

  attr_reader :content, :validated_claims, :restricted_information, :asked_fields, :lead_state, :bulk_started,
              :commercial_link, :allowed_phone_numbers, :escalation_approved

  def detect_violation
    disclosure = disclosure_violation
    return disclosure if disclosure

    CLAIM_PATTERNS.each do |claim, pattern|
      return claim if pattern.match?(content) && !validated_claims[claim]
    end

    lead_state_violation if lead_state
  end

  def disclosure_violation
    return :restricted_information if restricted_information.any? { |entry| content.downcase.include?(entry.to_s.downcase) }
    return :internal_name if ScanSolo::Commercial::Rules.internal_name?(content)

    return :unpublished_contact if unpublished_contact?

    :commercial_link_not_allowed if commercial_link_not_allowed?
  end

  def commercial_link_not_allowed?
    return false if commercial_link.blank?

    occurrences = content.scan(commercial_link).size
    escalation_approved ? occurrences > 1 : occurrences.positive?
  end

  def unpublished_contact?
    text = commercial_link.present? ? content.gsub(commercial_link, ' ') : content
    return true if WHATSAPP_LINK_PATTERN.match?(text)

    allowed = allowed_phone_numbers.map { |phone| normalize_phone(phone) }
    text.scan(PHONE_PATTERN).any? { |phone| allowed.exclude?(normalize_phone(phone)) }
  end

  def normalize_phone(phone)
    digits = phone.to_s.gsub(/\D/, '')
    digits.length.between?(10, 11) ? "55#{digits}" : digits
  end

  def lead_state_violation
    return :qualification_closed if lead_state.qualification[:status] == 'concluida' && asked_fields.any?

    limit = limit_violation
    return limit if limit
    return :confirmed_field_question if confirmed_field_asked?

    :field_not_missing if asked_fields.any? { |key| field_statuses[key] != 'faltante' }
  end

  def bulk_collection?
    lead_state.collection[:mode] == 'em_bloco' && lead_state.qualification[:status] == 'em_andamento'
  end

  def limit_violation
    return bulk_violation if bulk_collection?

    :question_limit if asked_fields.size > QUESTION_LIMIT
  end

  def bulk_violation
    pending = lead_state.relevant_pending_keys
    return :bulk_out_of_scope if (asked_fields - pending).any?

    :bulk_incomplete if bulk_started && (pending - asked_fields).any?
  end

  def field_statuses
    @field_statuses ||= lead_state.blocks.values.flatten.to_h { |field| [field[:key], field[:status]] }
  end

  def confirmed_field_asked?
    confirmed = field_statuses.select { |_key, status| status == 'confirmado' }.keys
    return true if asked_fields.intersect?(confirmed)

    spellings = confirmed.flat_map { |key| multi_token_spellings(key) }
    question_phrases.any? { |phrase| spellings.any? { |spelling| "_#{phrase}_".include?("_#{spelling}_") } }
  end

  def multi_token_spellings(key)
    label = ScanSolo::Qualification::FieldResolver::CATALOG.find { |entry| entry[:key] == key }[:label]
    spellings = [ScanSolo::Qualification::FieldResolver.normalize(label), *ScanSolo::Qualification::FieldResolver::SPELLINGS.fetch(key, [])]
    spellings.uniq.select { |spelling| spelling.include?('_') }
  end

  def question_phrases
    content.scan(/[^.!?\n]*\?/).map { |sentence| ScanSolo::Qualification::FieldResolver.normalize(sentence.gsub(/[[:punct:]]/, ' ')) }
  end
end
