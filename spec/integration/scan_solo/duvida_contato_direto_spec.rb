# frozen_string_literal: true

require 'rails_helper'

# A doubt the knowledge base does not answer gets Artur's contact as
# information only, through real turns (MockLlmProvider, no real HTTP).
RSpec.describe 'ScanSolo dúvida sem resposta: contato direto' do # rubocop:disable RSpec/DescribeClass
  let(:account) { create(:account, scansolo_enabled: true) }
  let(:inbox) { create(:inbox, account: account) }
  let(:contact) { create(:contact, account: account, name: 'Cliente Teste', email: nil, phone_number: nil, custom_attributes: {}) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact) }
  let(:stage) { :em_qualificacao }
  let!(:opportunity) do
    ScanSolo::PipelineOpportunity.create!(account: account, contact: contact, conversation: conversation, stage: stage)
  end
  let(:published_number) { '+5511999999999' }
  let(:link) do
    ScanSolo::Commercial::WhatsappLink.build(config: ScanSolo::AiAgentConfig.published_for(account), opportunity: opportunity.reload)
  end
  let(:first_text) do
    'Não tenho essa confirmação aqui. Se quiser, fale direto com o Artur, do nosso comercial, ' \
      "pelo e-mail vendas@example.com ou pelo WhatsApp: #{link}"
  end
  let(:repeat_text) { 'Essa eu também não tenho aqui. O Artur pode te responder pelo contato que enviei acima.' }
  let(:next_question) { "\n\nPara seguir com o orçamento por aqui, me informe: Metragem." }
  let(:payloads) { [] }

  before do
    allow(ScanSolo::Notifications::Publisher).to receive(:call)
    allow(ScanSolo::Quote::EmailThread).to receive(:post!)
    allow(ScanSolo::Knowledge::EmbeddingService).to receive(:call) do |content:, **|
      ScanSolo::TestMode::MockEmbeddingProvider.call(content: content)
    end
    ScanSolo::AiAgentConfig.draft_for!(account).update!(
      name: 'Agente ScanSolo', enabled: true, allowed_inbox_ids: [inbox.id], commercial_whatsapp_number: published_number,
      quote_recipient_email: 'vendas@example.com', required_qualification_fields: ['Metragem', 'Prazo desejado']
    )
    ScanSolo::AiAgent::PublishService.new(account: account).call
  end

  def action(id, **params)
    { 'action_id' => id, 'params' => params.deep_stringify_keys }
  end

  def doubt(reason = 'duvida_sem_resposta', reply: 'Vou verificar.', extra: [], **)
    { fixture_response: reply, fixture_actions: [action('escalate_to_commercial', reason: reason), *extra], ** }
  end

  # One response per model call, in order; the last one repeats.
  def run_turn(content, *responses)
    message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact, content: content)
    calls = 0
    provider = lambda do |**kwargs|
      payloads << kwargs[:payload]
      calls += 1
      ScanSolo::TestMode::MockLlmProvider.call(**kwargs, **responses.fetch([calls, responses.size].min - 1))
    end
    ScanSolo::AiTurn::TurnOrchestrator.call(message: message, llm_provider: provider)
    ScanSolo::AiTurn.find_by!(message_id: message.id)
  end

  def reply_of(turn)
    conversation.messages.outgoing.where(private: false).where('messages.id > ?', turn.message_id).sole.content
  end

  def events(type)
    ScanSolo::AuditEvent.where(subject: opportunity, event_type: type)
  end

  def expect_information_only(stage_name)
    expect(opportunity.reload).to have_attributes(stage: stage_name, escalated_to_commercial_at: nil, escalation_reason: nil, email_redirect_count: 0)
    expect(events('commercial.escalated').or(events('commercial.escalation_refused'))).to be_none
    expect(ScanSolo::ConversationExtension.resolve_for(conversation)).to be_ai_active
    expect(conversation.messages.where(private: true)).to be_none
    expect_no_email
  end

  def expect_no_email
    expect(ScanSolo::Notifications::Publisher).not_to have_received(:call)
    expect(ScanSolo::Quote::EmailThread).not_to have_received(:post!)
  end

  %w[em_contato em_qualificacao qualificado proposta_enviada].each do |stage_name|
    ScanSolo::Commercial::ContactShare::REASONS.each do |reason|
      context "with #{reason} in #{stage_name}" do
        let(:stage) { stage_name }

        it 'gives the contact on the first doubt, as information only' do
          turn = run_turn('Vocês fazem laudo para bombeiros?', doubt(reason))

          collecting = stage_name == 'em_qualificacao'
          expect(reply_of(turn)).to eq(collecting ? "#{first_text}#{next_question}" : first_text)
          expect(turn.reload.context_snapshot['asked_fields']).to eq(collecting ? ['metragem'] : [])
          expect(payloads.size).to eq(1)
          event = events('commercial.contact_shared').sole
          expect(event.payload).to include('reason' => reason, 'stage' => stage_name)
          expect(event.payload.to_json).not_to match(/5511999999999|example\.com/)
          expect_information_only(stage_name)
        end
      end
    end
  end

  it 'does not repeat the link on the second doubt and keeps the next question' do
    run_turn('Vocês fazem laudo?', doubt)
    turn = run_turn('E sondagem no mar?', doubt)

    expect(reply_of(turn)).to eq("#{repeat_text}#{next_question}")
    expect(turn.reload.context_snapshot['asked_fields']).to eq(['metragem'])
    expect(events('commercial.contact_shared').count).to eq(1)
    expect_information_only('em_qualificacao')
  end

  it 'varies the text when the doubts come in a row' do
    replies = ['Fazem laudo?', 'E sondagem no mar?', 'E drone?', 'E topografia?'].map { |question| reply_of(run_turn(question, doubt)) }

    again = 'Sobre isso também não tenho a informação. O melhor caminho é o contato do Artur que te passei.'
    expect(replies.drop(1)).to eq([repeat_text, again, repeat_text].map { |text| "#{text}#{next_question}" })
  end

  it 'keeps the model reply when the lead only answered the collection' do
    fields = action('qualification_field', fields: { metragem: '50 metros' })
    turn = run_turn('50 metros', doubt(reply: 'Anotado, 50 metros.', extra: [fields]))

    expect(reply_of(turn)).to eq('Anotado, 50 metros.')
    expect(events('commercial.contact_shared')).to be_none
    expect_information_only('em_qualificacao')
  end

  it 'gives the contact when the answer also brings a question' do
    fields = action('qualification_field', fields: { metragem: '50 metros' })
    turn = run_turn('50 metros. Fazem laudo?', doubt(extra: [fields]))

    expect(reply_of(turn)).to start_with(first_text)
  end

  it 'gives the contact in qualificado with the quote sent, where the gate would approve the link' do
    ScanSolo::QuoteRequest.create!(account: account, opportunity: opportunity, correlation_id: SecureRandom.uuid, sent_at: 1.day.ago)
    opportunity.update!(stage: :qualificado, email_redirect_count: 1)

    expect(reply_of(run_turn('Vocês fazem laudo?', doubt))).to eq(first_text)
    expect(opportunity.reload).to have_attributes(escalated_to_commercial_at: nil, email_redirect_count: 1)
  end

  # Without a number the action is not offered to the model (RF-19), so the attempt runs with it offered by hand.
  context 'without a published number' do
    let(:published_number) { nil }

    it 'gives only the e-mail' do
      message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact,
                                 content: 'Laudo?')
      turn = ScanSolo::AiTurn.create!(message: message, conversation: conversation, correlation_id: SecureRandom.uuid,
                                      guardrail_outcome: { 'allowed_actions' => ['escalate_to_commercial'] })
      result = ScanSolo::AiTurn::ModelInvoker::Result.new(content: 'Vou ver.', actions: doubt[:fixture_actions], asked_fields: [], summary: false,
                                                          provider: 'scansolo_test_mode', model: 'scansolo-mock-llm')

      ScanSolo::AiTurn::AttemptRunner.call(turn: turn, message: message, config: ScanSolo::AiAgentConfig.published_for(account), result: result,
                                           opportunity: opportunity, pending_updates: [])

      expect(reply_of(turn)).to eq('Não tenho essa confirmação aqui. Se quiser, fale direto com o Artur, do nosso comercial, ' \
                                   "pelo e-mail vendas@example.com.#{next_question}")
    end
  end

  describe 'regenerated and fallback attempts' do
    let(:blocked) { { fixture_response: 'Fale em https://api.whatsapp.com/send', fixture_actions: [] } }
    let(:failing_attempts) { [] }

    # The fixed text never violates, so the validator is made to block the first attempts.
    def block_attempts(count, violation)
      original = ScanSolo::AiTurn::OutputValidator.method(:call)
      allow(ScanSolo::AiTurn::OutputValidator).to receive(:call) do |**kwargs|
        failing_attempts << kwargs[:content]
        failing_attempts.size <= count ? { blocked: true, violation: violation } : original.call(**kwargs)
      end
    end

    it 'gives the contact once when the regenerated reply signals the doubt' do
      turn = run_turn('Vocês fazem laudo?', blocked, doubt)

      expect(payloads.size).to eq(2)
      expect(reply_of(turn)).to eq("#{first_text}#{next_question}")
      expect(events('commercial.contact_shared').count).to eq(1)
    end

    { 'regeneration' => 1, 'fallback' => 2 }.each do |name, count|
      it "keeps the first text and 1 audit after a rolled back delivery (#{name})" do
        block_attempts(count, :question_limit)

        turn = run_turn('Vocês fazem laudo?', doubt)

        expect(failing_attempts.size).to eq(count + 1)
        expect(turn).to be_succeeded
        expect(reply_of(turn)).to eq("#{first_text}#{next_question}")
        expect(events('commercial.contact_shared').count).to eq(1)
      end
    end
  end

  describe 'other subjects in the same message keep their own reply' do
    it 'answers the first request for a person' do
      turn = run_turn('Fazem laudo? Quero falar com uma pessoa', doubt(extra: [action('escalate_to_commercial', reason: 'pedido_humano')],
                                                                       reply: ScanSolo::Commercial::WhatsappLink::PLACEHOLDER))

      expect(reply_of(turn)).to eq(I18n.t('scan_solo.commercial.human_request.first'))
      expect(events('commercial.escalation_refused').sole.payload).to include('reason' => 'pedido_humano')
      expect(events('commercial.contact_shared')).to be_none
    end

    it 'answers a negotiation signalled by lead_state_update' do
      turn = run_turn('Fazem laudo? E tem desconto?', doubt(extra: [action('lead_state_update', negotiation_requested: true)]))

      expect(reply_of(turn)).to include('Os valores e prazos vêm na proposta')
      expect(events('commercial.contact_shared')).to be_none
    end

    it 'keeps the reply to "é uma IA?"' do
      turn = run_turn('Você é uma IA?', doubt(reply: 'Sou o especialista virtual da ScanSOLO.'))

      expect(reply_of(turn)).to eq('Sou o especialista virtual da ScanSOLO.')
      expect(events('commercial.contact_shared')).to be_none
    end

    it 'keeps the completion reply when the turn concludes the qualification' do
      fields = action('qualification_field', fields: { metragem: '500', prazo_desejado: '30 dias' })
      turn = run_turn('São 500 m², em 30 dias. Fazem laudo?', doubt(extra: [fields]))

      expect(opportunity.reload).to be_qualificado
      expect(reply_of(turn)).to eq(I18n.t('scan_solo.qualification.completed_reply'))
      expect(events('commercial.contact_shared')).to be_none
    end
  end

  %w[ganho perdido].each do |stage_name|
    context "when the opportunity is #{stage_name}" do
      let(:stage) { stage_name }

      it 'keeps the refusal of the gate' do
        run_turn('Fazem laudo?', doubt)

        expect(events('commercial.escalation_refused').count).to eq(1)
        expect(events('commercial.contact_shared')).to be_none
      end
    end
  end

  describe 'list collection' do
    let(:writer) { ScanSolo::LeadState::Writer.new(lead_state: opportunity.lead_state) }

    before { writer.set_intent!(intent: 'orcamento', source_message_id: nil) }

    it 'does not record the list offer replaced by the contact' do
      turn = run_turn('Fazem laudo?', doubt(reply: 'Posso te mandar a lista?'))

      expect(turn.context_snapshot['collection_offer_instructed']).to be(true)
      expect(reply_of(turn)).to eq("#{first_text}#{next_question}")
      expect(opportunity.lead_state.reload.collection_offered_at).to be_nil
    end

    it 'asks 1 field on the turn that accepts the list' do
      writer.record_collection_offer!(at: 1.minute.ago, source_message_id: nil)
      turn = run_turn('Pode mandar. Fazem laudo?', doubt(extra: [action('lead_state_update', collection_mode: 'em_bloco')]))

      expect(reply_of(turn)).to eq("#{first_text}#{next_question}")
      expect(opportunity.lead_state.reload.collection_mode).to eq('em_bloco')
    end
  end

  it 'does not defer the cadence' do
    definition = ScanSolo::CadenceDefinition.create!(stage: 'em_qualificacao', version: 1, offsets: [2])
    run_turn('Fazem laudo?', doubt)
    attempt = ScanSolo::Cadence::EnrollmentService.call(opportunity: opportunity.reload, cadence_definition: definition).attempts.sole

    travel_to(Time.find_zone('America/Sao_Paulo').now.next_day.change(hour: 12)) { ScanSolo::CadenceDueAttemptJob.perform_now }

    expect(attempt.reload).to have_attributes(result: 'dispatched', last_block_reason: nil)
  end
end
