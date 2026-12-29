# Dúvida que a base não responde: the commercial contact (Artur) is given as
# information only. ScanSolo::Actions::EscalateToCommercialAction keeps these
# reasons out of ScanSolo::Commercial::EscalationService while the opportunity
# is open -- no gate decision, mark, counter, notice, stage change or handoff --
# and ScanSolo::AiTurn::AttemptRunner writes the fixed reply. The link goes out
# once per opportunity: the EVENT audit, recorded in the attempt savepoint, is
# what tells the first doubt from the next ones. No phone or e-mail in it.
module ScanSolo::Commercial::ContactShare
  EVENT = 'commercial.contact_shared'.freeze
  REASONS = %w[duvida_sem_resposta sem_informacao_base].freeze

  def self.applies?(reason:, opportunity:)
    REASONS.include?(reason) && !opportunity.ganho? && !opportunity.perdido?
  end

  def self.shared?(opportunity)
    ScanSolo::AuditEvent.exists?(subject: opportunity, event_type: EVENT)
  end

  def self.record!(opportunity:, reason:, turn:)
    ScanSolo::AuditLogger.record!(
      subject: opportunity, event_type: EVENT, correlation_id: turn.correlation_id,
      payload: { reason: reason, conversation_id: opportunity.conversation_id, message_id: turn.message_id, stage: opportunity.stage }
    )
  end
end
