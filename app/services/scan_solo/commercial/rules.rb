# Escalação comercial RF-01/RF-07/RF-08/RF-20/RF-22: the shared commercial
# contact rules. E164_PHONE_REGEXP is the single server rule for phone numbers
# (lead creation and the published commercial WhatsApp number).
# INTERNAL_NAME_PATTERN matches the internal contact name that must never reach
# the lead; `internal_name?` ignores case and accents. `identity_question?`
# (correção de loops RF-06) tells "é uma IA?" from a request for a person: any
# wording of PERSON_REQUEST_PATTERN makes it a request, and "ia" counts only as
# a noun, never as the verb ("a obra ia começar").
module ScanSolo::Commercial::Rules
  E164_PHONE_REGEXP = /\A\+[1-9]\d{1,14}\z/
  INTERNAL_NAME_PATTERN = /luciano/i
  IDENTITY_PATTERN = /
    \b(uma|com|por|pela)\sia\b | \bia\s*\? |
    \b(inteligencia\sartificial|robo|bot|chatbot)\b |
    \b(voce|vc)\b.*\b(pessoa|humano|humana)\b |
    \b(falando|conversando)\scom\b.*\b(pessoa|humano|humana)\b
  /x
  PERSON_REQUEST_PATTERN = /\b(quero|queria|prefiro|preciso|gostaria|posso|pode|poderia|consigo|chama|chamar|passa|atendente|falar\scom)\b/

  def self.internal_name?(text)
    I18n.transliterate(text.to_s).match?(INTERNAL_NAME_PATTERN)
  end

  def self.identity_question?(text)
    normalized = I18n.transliterate(text.to_s).downcase
    normalized.match?(IDENTITY_PATTERN) && !normalized.match?(PERSON_REQUEST_PATTERN)
  end
end
