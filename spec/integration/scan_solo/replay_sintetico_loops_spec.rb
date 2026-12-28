# frozen_string_literal: true

require 'rails_helper'

# Correção de loops RNF-08 (critério 9): deterministic replay of 7 fictitious
# conversations, 1 per failure pattern, with the model output of every turn
# recorded in `spec/fixtures/files/replay_correcao_loops/*.json`. The recorded
# output repeats the model's own mistakes on purpose (asks an answered field,
# states a price, announces a refused contact), so the replay proves what the
# customer receives. Each turn runs the real
# ScanSolo::AiTurn::TurnOrchestrator with ScanSolo::TestMode::MockLlmProvider;
# no real LLM is called. The fixtures stay out of any `scan_solo` path because
# `scripts/ralph-test.sh` hands every file under one to rspec.
RSpec.describe 'ScanSolo replay sintético dos loops de qualificação' do # rubocop:disable RSpec/DescribeClass
  fixture_paths = Rails.root.glob('spec/fixtures/files/replay_correcao_loops/*.json')
  patterns = %w[obrigatorio_inferido email_para_envio pergunta_ia_repetida atendente_repetido preco_repetido em_bloco resposta_parcial]

  let(:account) { create(:account, scansolo_enabled: true) }
  let(:inbox) { create(:inbox, account: account, enable_auto_assignment: false) }
  let(:quote_inbox) { create(:channel_email, account: account).inbox }
  let(:contact) { create(:contact, account: account, name: 'Cliente Teste', email: nil, phone_number: nil, custom_attributes: {}) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact) }
  let(:opportunity) do
    ScanSolo::PipelineOpportunity.create!(account: account, contact: contact, conversation: conversation, stage: replay['stage'])
  end
  let(:commercial_email) { 'vendas@example.com' }

  def publish_config!
    ScanSolo::AiAgentConfig.draft_for!(account).update!(
      name: 'Agente ScanSolo', enabled: true, allowed_inbox_ids: [inbox.id], commercial_whatsapp_number: '+5511999999999',
      quote_inbox_id: quote_inbox.id, quote_recipient_email: commercial_email, required_qualification_fields: replay['required_fields']
    )
    ScanSolo::AiAgent::PublishService.new(account: account).call
  end

  def public_replies
    conversation.messages.outgoing.where(private: false).order(:id)
  end

  def answered_fields
    opportunity.lead_state.reload.fields.reject { |_key, field| field['status'] == 'faltante' }.keys
  end

  def recorded_provider(model)
    lambda do |**kwargs|
      ScanSolo::TestMode::MockLlmProvider.call(**kwargs, fixture_response: model['reply'], fixture_actions: model['actions'],
                                                         fixture_asked_fields: model['asked_fields'])
    end
  end

  # Runs 1 recorded turn, checks its single public reply (RNF-02) and returns
  # the fields it asked that were already answered before it.
  def replay_turn(recorded)
    answered = answered_fields
    message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact,
                               content: recorded['lead'])
    ScanSolo::AiTurn::TurnOrchestrator.call(message: message, llm_provider: recorded_provider(recorded['model']))

    turn = ScanSolo::AiTurn.find_by!(message_id: message.id)
    expect(public_replies.where('messages.id > ?', message.id).pluck(:id)).to eq([turn.response_message_id])
    perform_enqueued_jobs(only: ScanSolo::QuoteRequestJob)
    turn.context_snapshot['asked_fields'] & answered
  end

  it 'covers the 7 failure patterns with fictitious data only (RNF-04)' do
    expect(fixture_paths.map { |path| JSON.parse(path.read)['pattern'] }).to match_array(patterns)

    text = fixture_paths.map(&:read).join("\n")
    expect(text.scan(/[^\s"]+@[^\s"]+/)).to all(end_with('@example.com'))
    expect(text.scan(/\+?\d[\d\s().-]{8,}\d/) - ['+5511999999999']).to be_empty
  end

  fixture_paths.each do |path|
    describe path.basename.to_s do
      let(:replay) { JSON.parse(path.read) }

      before do
        allow(ScanSolo::Notifications::EmailAdapter).to receive(:call)
          .and_return(ScanSolo::Notifications::Publisher::Result.new(success: true, reason: nil))
        allow(ScanSolo::Knowledge::EmbeddingService).to receive(:call) do |content:, **|
          ScanSolo::TestMode::MockEmbeddingProvider.call(content: content)
        end
        opportunity
        publish_config!
      end

      it 'has no loop, repeated field or price, and requests the quote when expected' do
        asked_again = replay['turns'].map { |recorded| replay_turn(recorded) }

        replies = public_replies.pluck(:content)
        values_text = I18n.t('scan_solo.commercial.email_first.before_qualified', email: commercial_email)
        expect(asked_again).to all(be_empty)
        expect(replies.each_cons(2).select { |previous, current| previous == current }).to be_empty
        expect(replies.count { |reply| reply.start_with?(values_text) }).to be <= 1
        expect(replies.grep(ScanSolo::AiTurn::OutputValidator::PRICE_PATTERN)).to be_empty
        expect(ScanSolo::QuoteRequest.where(opportunity: opportunity).count).to eq(replay['expect_quote_request'] ? 1 : 0)
      end
    end
  end
end
