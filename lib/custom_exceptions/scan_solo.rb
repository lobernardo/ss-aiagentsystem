module CustomExceptions::ScanSolo
end

class CustomExceptions::ScanSolo::ProposalIntegrationNotConfigured < StandardError; end
class CustomExceptions::ScanSolo::CadenceDefinitionMissing < StandardError; end
class CustomExceptions::ScanSolo::Forbidden < StandardError; end

# RF-05/RF-09: a "Novo lead" registration refused by a database-dependent rule
# (`contact_opted_out`, `contact_conflict`, `opportunity_exists`); the
# controller maps it to 422 `{ error: code }` (+ `opportunity_id`).
class CustomExceptions::ScanSolo::ManualLeadRejected < StandardError
  attr_reader :code, :opportunity_id

  def initialize(code, opportunity_id = nil)
    @code = code
    @opportunity_id = opportunity_id
    super(code)
  end
end

# RF-14: the published quote inbox setup cannot carry the quote e-mails;
# `reason` ∈ quote_inbox_missing, quote_inbox_not_email, quote_inbox_allowlisted.
class CustomExceptions::ScanSolo::QuoteInboxMisconfigured < StandardError
  attr_reader :reason

  def initialize(reason)
    @reason = reason
    super(reason)
  end
end

# RNF-01: an e-mail message would be created inside an open transaction.
class CustomExceptions::ScanSolo::DeliveryInsideTransaction < StandardError; end

# Correção de loops RF-09 / CT-03: a quote inbox e-mail was addressed outside
# the allowed recipients; nothing was created or sent.
class CustomExceptions::ScanSolo::RecipientNotAllowed < StandardError; end

# RF-39: a negotiation notification adapter answered failure; reported to the
# tracker without undoing the negotiation.
class CustomExceptions::ScanSolo::NegotiationNotificationFailed < StandardError; end

# RF-56 / CT-12: a manual quote-request resend refused; the controller maps it
# to 422 `{ error: code }` (quote_request_closed, quote_request_not_eligible,
# quote_inbox_misconfigured).
class CustomExceptions::ScanSolo::QuoteRequestResendRejected < StandardError
  attr_reader :code

  def initialize(code)
    @code = code
    super(code)
  end
end

# CT-08 / RF-20 / RF-23: a manual decision on a pending quote reply refused;
# the controller maps it to 422 `{ error: code }` (already_linked,
# quote_request_closed, already_discarded, not_discardable).
class CustomExceptions::ScanSolo::QuoteReplyRejected < StandardError
  attr_reader :code

  def initialize(code)
    @code = code
    super(code)
  end
end

# CT-02 / CT-03 / CT-04: an approve, reject or send action refused by the
# version state; the controller maps it to 422 `{ error: code }`
# (not_awaiting_approval, not_current_version, already_sent, approval_required).
class CustomExceptions::ScanSolo::ProposalActionRejected < StandardError
  attr_reader :code

  def initialize(code)
    @code = code
    super(code)
  end
end

# CT-09 / RF-09: a lead e-mail update refused; the controller maps it to 422
# `{ error: code }` (invalid_email, contact_conflict).
class CustomExceptions::ScanSolo::LeadEmailRejected < StandardError
  attr_reader :code

  def initialize(code)
    @code = code
    super(code)
  end
end

# RF-17 / CT-05: an uploaded `.docx` proposal template refused at the request
# boundary; `code` ∈ invalid_docx, missing_placeholders, split_placeholders,
# unknown_placeholders and `placeholders` holds only placeholder names (sorted,
# unique, no braces) — never template content (RNF-04).
class CustomExceptions::ScanSolo::ProposalTemplateInvalid < StandardError
  attr_reader :code, :placeholders

  def initialize(code, placeholders: nil)
    @code = code
    @placeholders = placeholders
    super(code)
  end
end

# RF-08: the rendered `.docx` still has `{{NAME}}` placeholders (names in
# `placeholders`) or is not a well-formed document.
class CustomExceptions::ScanSolo::ProposalRenderFailed < StandardError
  attr_reader :placeholders

  def initialize(placeholders: [])
    @placeholders = placeholders
    super(['template_render_failed', *placeholders].join(' '))
  end
end

# CT-04 / RF-09 / RF-11: Gotenberg conversion failures. Messages carry only an
# HTTP status or error class, never the request or response body (RNF-04).
# Timeout, connection error or 5xx (retried by the job, then provider_unavailable).
class CustomExceptions::ScanSolo::GotenbergUnavailable < StandardError; end
# 4xx (provider_rejected, no retry).
class CustomExceptions::ScanSolo::GotenbergRejected < StandardError; end
# 200 whose body is not a readable PDF with at least 1 page (template_render_failed).
class CustomExceptions::ScanSolo::GotenbergInvalidPdf < StandardError; end

# RF-15 / RF-20 / CT-03 / CT-04: "Marcar proposta enviada manualmente" refused;
# the controller maps it to 422 `{ error: code }` (quote_request_missing,
# quote_request_closed, invalid_stage).
class CustomExceptions::ScanSolo::HandledManuallyRejected < StandardError
  attr_reader :code

  def initialize(code)
    @code = code
    super(code)
  end
end
