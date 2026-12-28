# frozen_string_literal: true

require 'rails_helper'

# Correção de loops de qualificação, critérios 1-6, 8 e 10 (RF-01..RF-09,
# RF-11, RNF-02, RNF-03, RNF-04, RNF-09), 1 example each. Every turn runs the
# real ScanSolo::AiTurn::TurnOrchestrator with
# ScanSolo::TestMode::MockLlmProvider and WebMock blocking any real HTTP;
# native events reach ScanSolo::ConversationListener the way
# EventDispatcherJob delivers them, and the proposal goes through the
# built-in MockProvider. `run_turn` checks every reply: exactly 1 public
# message per inbound one (RNF-02) and 0 price (RNF-03).
RSpec.describe 'ScanSolo correção de loops de qualificação' do # rubocop:disable RSpec/DescribeClass
  let(:account) { create(:account, scansolo_enabled: true) }
  let(:inbox) { create(:inbox, account: account, enable_auto_assignment: false) }
  let(:quote_inbox) { create(:channel_email, account: account).inbox }
  let(:contact) { create(:contact, account: account, name: 'Cliente Teste', email: nil, phone_number: nil, custom_attributes: {}) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact) }
  let(:stage) { :em_qualificacao }
  let!(:opportunity) do
    ScanSolo::PipelineOpportunity.create!(account: account, contact: contact, conversation: conversation, stage: stage)
  end
  let(:required_fields) { ['Área', 'Prazo desejado'] }
  let(:confirmed_fields) { {} }
  let(:commercial_email) { 'vendas@example.com' }
  let(:lead_email) { 'cliente@example.com' }
  let(:values_text) { I18n.t('scan_solo.commercial.email_first.before_qualified', email: commercial_email) }

  before do
    allow(ScanSolo::Notifications::EmailAdapter).to receive(:call)
      .and_return(ScanSolo::Notifications::Publisher::Result.new(success: true, reason: nil))
    allow(ScanSolo::Knowledge::EmbeddingService).to receive(:call) do |content:, **|
      ScanSolo::TestMode::MockEmbeddingProvider.call(content: content)
    end
    ScanSolo::AiAgentConfig.draft_for!(account).update!(
      name: 'Agente ScanSolo', enabled: true, allowed_inbox_ids: [inbox.id], commercial_whatsapp_number: '+5511999999999',
      quote_inbox_id: quote_inbox.id, quote_recipient_email: commercial_email, required_qualification_fields: required_fields
    )
    ScanSolo::AiAgent::PublishService.new(account: account).call
    opportunity.lead_state.update!(
      intent: 'orcamento', fields: confirmed_fields.transform_values { |value| { 'value' => value, 'status' => 'confirmado' } }
    )
  end

  # One MockLlmProvider response per model call, in order (the last one
  # repeats). Returns the turn and its single public reply.
  def run_turn(content, *responses, target: conversation)
    message = create(:message, account: account, inbox: inbox, conversation: target, message_type: :incoming, sender: target.contact,
                               content: content)
    calls = 0
    provider = lambda do |**kwargs|
      calls += 1
      ScanSolo::TestMode::MockLlmProvider.call(**kwargs, **responses.fetch([calls, responses.size].min - 1))
    end
    ScanSolo::AiTurn::TurnOrchestrator.call(message: message, llm_provider: provider)

    reply = target.messages.outgoing.where(private: false).where('messages.id > ?', message.id).sole
    expect(reply.content).not_to match(ScanSolo::AiTurn::OutputValidator::PRICE_PATTERN)
    [ScanSolo::AiTurn.find_by!(message_id: message.id, response_message_id: reply.id), reply]
  end

  def response(reply, *actions, asked_fields: [])
    { fixture_response: reply, fixture_actions: actions, fixture_asked_fields: asked_fields }
  end

  def fields_action(fields)
    { 'action_id' => 'qualification_field', 'params' => { 'fields' => fields } }
  end

  def escalate(reason)
    { 'action_id' => 'escalate_to_commercial', 'params' => { 'reason' => reason } }
  end

  def notify_listener(name, message)
    ScanSolo::ConversationListener.instance.public_send(name, Events::Base.new(name, Time.zone.now, { message: message }))
  end

  def audits(event_type)
    ScanSolo::AuditEvent.where(event_type: event_type)
  end

  def report
    today = Time.current.in_time_zone(ScanSolo::Reports::Period::TIMEZONE).to_date
    ScanSolo::Reports::ReportBuilder.call(account: account, period: ScanSolo::Reports::Period.resolve(period: 'month', anchor: today))
  end

  describe 'critério 1: 9 required fields confirmed and area inferido (RF-01, RF-03)' do
    let(:required_fields) do
      ['Nome', 'Empresa', 'Telefone', 'E-mail', 'Objetivo do serviço', 'Endereço da obra', 'Cidade / UF', 'Área', 'Profundidade de interesse',
       'Prazo desejado']
    end
    let(:confirmed_fields) do
      { 'nome' => 'Cliente Teste', 'empresa' => 'Empresa Exemplo', 'telefone' => '+5511999999999', 'email' => lead_email,
        'tipo_intervencao' => 'Localizar redes', 'endereco_obra' => 'Rua Exemplo, 100', 'cidade_uf' => 'São Paulo / SP',
        'profundidade' => '2 metros', 'prazo_desejado' => '30 dias' }
    end

    it 'concludes, creates 1 quote request, sends the area "(a confirmar)" and asks 0 complementary fields' do
      # 3 complementary fields are blocked twice, so the fallback picks what to ask.
      asking_turn, = run_turn('O que mais você precisa saber?',
                              response('Qual o cargo, o bairro e quantas diárias?', asked_fields: %w[cargo bairro diarias]))
      concluding_turn, reply = run_turn('Uns 800 m², mais ou menos',
                                        response('Anotado! Qual o bairro?', fields_action('area' => { 'value' => '800 m²', 'status' => 'inferido' }),
                                                 asked_fields: ['bairro']))
      perform_enqueued_jobs(only: ScanSolo::QuoteRequestJob)

      expect(asking_turn.context_snapshot['asked_fields']).to eq(['area'])
      expect(concluding_turn.context_snapshot['asked_fields']).to eq([])
      expect(reply.content).to eq(I18n.t('scan_solo.qualification.completed_reply'))
      expect(opportunity.lead_state.reload).to be_concluida
      expect(opportunity.reload).to be_qualificado
      email = Message.find(ScanSolo::QuoteRequest.where(opportunity: opportunity).sole.request_message_id)
      expect(email.content).to include("800 m² #{I18n.t('scan_solo.quote.email.to_confirm')}")
      expect(email.content_attributes['to_emails']).to eq([commercial_email])
    end
  end

  describe 'critério 2: an e-mail given only "para envio" (RF-02)' do
    let(:required_fields) { %w[Área E-mail] }
    let(:confirmed_fields) { { 'area' => '800 m²' } }

    it 'fills the main e-mail, mirrors it on the contact and concludes' do
      run_turn("Pode mandar a proposta para #{lead_email}", response('Anotado!', fields_action('email_envio_proposta' => lead_email)))
      perform_enqueued_jobs(only: ScanSolo::QuoteRequestJob)

      expect(opportunity.lead_state.reload).to be_concluida
      expect(opportunity.lead_state.fields['email']).to include('value' => lead_email, 'status' => 'confirmado')
      expect(contact.reload.email).to eq(lead_email)
      expect(opportunity.reload).to be_qualificado
      expect(ScanSolo::QuoteRequest.where(opportunity: opportunity).count).to eq(1)
    end
  end

  describe 'critério 3: "é uma IA?" twice, signalled by the model as pedido_humano (RF-06)' do
    let(:answer) { response('Sim, sou o especialista virtual da ScanSOLO. Como posso ajudar na sua obra?', escalate('pedido_humano')) }
    let(:announcing_contact) do
      response("Sou o especialista virtual. Fale com o Artur: #{ScanSolo::Commercial::WhatsappLink::PLACEHOLDER}", escalate('pedido_humano'))
    end

    it 'answers as the virtual specialist with no values text, link or commercial audit, in qualificado too' do
      replies = [announcing_contact, answer].map { |model| run_turn('Estou conversando com inteligência artificial?', model).last.content }

      opportunity.update!(stage: :qualificado)
      ScanSolo::QuoteRequest.create!(account: account, opportunity: opportunity, correlation_id: SecureRandom.uuid, sent_at: 1.day.ago)
      replies << run_turn('Estou conversando com inteligência artificial?', announcing_contact).last.content

      expect(replies).to all(include('especialista virtual da ScanSOLO'))
      expect(replies.join("\n")).not_to include(values_text)
      expect(replies.join("\n")).not_to include('wa.me/')
      expect(replies.join("\n")).not_to include('{{')
      expect(ScanSolo::AuditEvent.where('event_type LIKE ?', 'commercial.%')).to be_none
      expect(opportunity.reload).to have_attributes(escalated_to_commercial_at: nil, email_redirect_count: 0)
    end
  end

  describe 'critério 4: "Falar com atendente" repeated in em_qualificacao (RF-05, RF-07)' do
    let(:model) { response("Claro, fale com o Artur: #{ScanSolo::Commercial::WhatsappLink::PLACEHOLDER}", escalate('pedido_humano')) }
    let(:published_link) do
      ScanSolo::Commercial::WhatsappLink.build(config: ScanSolo::AiAgentConfig.published_for(account), opportunity: opportunity)
    end

    it 'tries the collection once, then hands over the link, never repeating the previous text', :aggregate_failures do
      first = run_turn('Falar com atendente', model).last.content
      expect(first).to eq(I18n.t('scan_solo.commercial.human_request.first'))
      expect(audits('commercial.escalated')).to be_none

      second = run_turn('Falar com atendente', model).last.content
      expect(second.scan('wa.me/').size).to eq(1)
      expect(second).to include("#{published_link} ")
      expect(second).not_to include(values_text)
      expect(audits('commercial.escalated').count).to eq(1)
      expect(opportunity.reload).to have_attributes(stage: 'em_qualificacao', escalation_reason: 'pedido_humano',
                                                    escalated_to_commercial_at: be_present)

      third = run_turn('Falar com atendente', model).last.content
      expect(third).to eq(I18n.t('scan_solo.commercial.human_request.approved_repeat', link: published_link, email: commercial_email))
      expect(third).to end_with(published_link)
      expect(third).not_to eq(second)
      expect(opportunity.reload).to be_em_qualificacao
    end
  end

  describe 'critério 5: "Quero um orçamento" as the 1st message (RF-04, RNF-09)' do
    let(:stage) { :em_contato }

    before { opportunity.lead_state.update!(intent: nil) }

    it 'explains the values once and keeps collecting until the conclusion' do
      intent = { 'action_id' => 'lead_state_update', 'params' => { 'intent' => 'orcamento' } }
      budget = escalate('assunto_orcamento')

      replies = [
        run_turn('Quero um orçamento', response('Claro! Qual a área?', intent, budget, asked_fields: ['area'])),
        run_turn('E quanto custa?', response('Os valores vêm na proposta. Qual a área?', budget, asked_fields: ['area'])),
        run_turn('São 800 m². Qual o valor?', response('Anotado! Qual o prazo?', fields_action('area' => '800 m²'), budget,
                                                       asked_fields: ['prazo_desejado'])),
        run_turn('30 dias. E o valor?', response('Anotado!', fields_action('prazo_desejado' => '30 dias'), budget))
      ].map { |_turn, reply| reply.content }

      expect(replies.first).to start_with(values_text)
      expect(replies.count { |reply| reply.start_with?(values_text) }).to eq(1)
      expect(replies[1..2]).to eq(['Os valores vêm na proposta. Qual a área?', 'Anotado! Qual o prazo?'])
      expect(replies.last).to eq(I18n.t('scan_solo.commercial.email_first.quote_pending', email: commercial_email))
      expect(opportunity.reload).to be_qualificado
    end
  end

  describe 'critério 6: the only AI reply failed (RF-08)' do
    let(:other_conversation) { create(:conversation, account: account, inbox: inbox) }

    before do
      ScanSolo::PipelineOpportunity.create!(account: account, contact: other_conversation.contact, conversation: other_conversation, stage: stage)
    end

    it 'counts the lead as undelivered and leaves 1 private note and 1 audit, through message_updated' do
      failed = run_turn('Olá', response('Olá! Como posso ajudar?')).last
      delivered = run_turn('Bom dia', response('Bom dia! Como posso ajudar?'), target: other_conversation).last

      failed.update!(status: :failed, external_error: '131026: Message undeliverable')
      delivered.update!(status: :delivered)
      2.times { [failed, delivered].each { |message| notify_listener('message_updated', message) } }

      expect(report[:summary]).to include(responded: { total: 1 }, undelivered: { total: 1 })
      expect(conversation.messages.where(private: true).sole.content).to include('131026: Message undeliverable')
      expect(audits('ai_reply.delivery_failed').sole).to have_attributes(
        subject: opportunity, payload: { 'message_id' => failed.id, 'external_error' => '131026: Message undeliverable' }
      )
      expect(other_conversation.messages.where(private: true)).to be_none
      expect(conversation.messages.outgoing.where(private: false)).to eq([failed])
    end
  end

  describe 'critério 8: an e-mail of the quote inbox to the lead (RF-09)' do
    it 'raises, creates 0 messages and records 1 refusal without the address' do
      contact.update!(email: lead_email)
      thread = ScanSolo::Quote::EmailThread.open!(inbox: quote_inbox, recipient: lead_email, subject: 'Orçamento', marker: 'quote_request')
      email = ScanSolo::Quote::EmailComposer.correction(problems: [])

      expect do
        ScanSolo::Quote::EmailThread.post!(conversation: thread, recipient: lead_email, email: email,
                                           additional_attributes: { 'scansolo_origin' => 'quote_request_email' })
      end.to(raise_error { |error| expect(error.class.name).to eq('CustomExceptions::ScanSolo::RecipientNotAllowed') })

      expect(thread.messages).to be_none
      expect(audits('quote_email.recipient_refused').sole).to have_attributes(subject: thread, payload: { 'origin' => 'quote_request_email' })
    end
  end

  describe 'critério 10: after the qualification e-mail (RF-11)' do
    let(:stage) { :em_contato }
    let(:confirmed_fields) { { 'area' => '800 m²' } }
    let(:commercial_reply) do
      <<~TEXT
        === RESPOSTA DO ORÇAMENTO ===
        Valor total: R$ 12.500,00
        Prazo/cronograma: 30 dias
        Escopo/atividades: Levantamento de redes
        Condições de pagamento: 50% na assinatura
        Observações comerciais:
        === FIM ===
      TEXT
    end
    let(:scheduled_attempts) do
      ScanSolo::CadenceAttempt.scheduled.joins(:enrollment).where(scan_solo_cadence_enrollments: { opportunity_id: opportunity.id })
    end

    before do
      %w[em_contato em_qualificacao proposta_enviada].each do |name|
        ScanSolo::CadenceDefinition.create!(stage: name, version: 1, offsets: [24, 72])
      end
      ScanSolo::Cadence::EnrollmentService.call(opportunity: opportunity,
                                                cadence_definition: ScanSolo::CadenceDefinition.find_by!(stage: 'em_contato'))
      # Control: a lead stalled for another reason stays in the list.
      other = create(:conversation, account: account, inbox: inbox)
      ScanSolo::PipelineOpportunity.create!(account: account, contact: other.contact, conversation: other, stage: :em_contato)
    end

    it 'has no follow-up, is never stalled and turns the commercial reply into 1 version awaiting approval', :aggregate_failures do
      expect(scheduled_attempts.count).to eq(2)

      run_turn('Preciso em 30 dias', response('Anotado!', fields_action('prazo_desejado' => '30 dias')))
      perform_enqueued_jobs(only: ScanSolo::QuoteRequestJob)

      quote_request = ScanSolo::QuoteRequest.where(opportunity: opportunity).sole
      expect(quote_request).to be_awaiting_reply
      expect(opportunity.reload).to be_qualificado
      expect(scheduled_attempts.reload).to be_none
      origins = conversation.messages.outgoing.order(:id).map { |message| message.additional_attributes['scansolo_origin'] }
      expect(origins).to eq(%w[ai quote_notice])

      travel_to(49.hours.from_now) do
        body = report
        expect(body[:stalled].pluck(:stage)).to eq(['em_contato'])
        expect(body[:funnel]).to include({ stage: 'qualificado', active: 1, stalled: 0 }, { stage: 'em_contato', active: 0, stalled: 1 })
      end

      thread = quote_request.email_conversation
      message = create(:message, account: account, inbox: quote_inbox, conversation: thread, message_type: :incoming, sender: thread.contact,
                                 content: commercial_reply)
      perform_enqueued_jobs(only: ScanSolo::QuoteReplyJob) { notify_listener('message_created', message) }

      expect(quote_request.reload.proposal_versions.sole).to be_awaiting_approval
      expect(opportunity.reload).to be_qualificado
      expect(scheduled_attempts.reload).to be_none
    end
  end
end
