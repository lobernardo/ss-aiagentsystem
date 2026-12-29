# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ScanSolo::AiTurn::PromptBuilder do
  let(:account) { create(:account, scansolo_enabled: true) }
  let(:inbox) { create(:inbox, account: account) }
  let(:contact) do
    create(:contact, account: account, name: 'Contato Joana', custom_attributes: { 'budget' => 'orcamento-5000' })
  end
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact: contact) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:rule_values) do
    {
      role: 'papel-vendedor', objective: 'objetivo-vender', persona: 'persona-amigavel', tone: 'tom-cordial',
      instructions: 'instrucao-especial sk-live_abcdefghijklmnop', service_rules: 'regra-atendimento',
      service_hours: 'horario-9-18', response_limits: 'limite-curto', transfer_criteria: 'criterio-transferir',
      restricted_information: ['segredo-margem'], qualification_playbook: { 'passo' => 'playbook-perguntar-area' },
      required_qualification_fields: %w[budget area]
    }
  end
  let(:config) do
    draft = ScanSolo::AiAgentConfig.draft_for!(account)
    draft.update!(rule_values.merge(name: 'Agente', enabled: true, allowed_inbox_ids: [inbox.id]))
    ScanSolo::AiAgent::PublishService.new(account: account).call
  end
  let(:source) do
    ScanSolo::KnowledgeSource.create!(account: account, added_by: admin, source_type: :faq, origin: 'manual',
                                      title: 'Titulo-Fonte-Precos', content: 'conteudo-conhecimento sobre planos')
  end

  before do
    ScanSolo::PipelineOpportunity.create!(account: account, contact: contact, conversation: conversation, stage: :em_contato)
    ScanSolo::Knowledge::IngestionService.call(source: source, embedding_provider: ScanSolo::TestMode::MockEmbeddingProvider)
    allow(ScanSolo::Knowledge::EmbeddingService).to receive(:call) do |content:, **|
      ScanSolo::TestMode::MockEmbeddingProvider.call(content: content)
    end
    allow(ScanSolo::AiTurn::ContextAssembler).to receive(:call).and_wrap_original do |original, **kwargs|
      original.call(**kwargs, memory_provider: ->(**) { [{ 'fato' => 'memoria-prefere-whatsapp' }] })
    end
  end

  def run_turn
    create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing, content: 'historico-resposta')
    message = create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact,
                               content: 'historico-pergunta sobre planos')
    ScanSolo::AiTurn::TurnOrchestrator.call(message: message, llm_provider: ScanSolo::TestMode::MockLlmProvider)
    ScanSolo::AiTurn.find_by!(message_id: message.id)
  end

  describe 'RF-05: the provider payload carries every rule field and context block' do
    it 'contains each of the 12 rule values, with redaction applied to the whole payload' do
      config
      run_turn
      serialized = ScanSolo::TestMode::MockLlmProvider.last_payload.to_json

      %w[papel-vendedor objetivo-vender persona-amigavel tom-cordial instrucao-especial regra-atendimento horario-9-18
         limite-curto criterio-transferir segredo-margem playbook-perguntar-area].each do |value|
        expect(serialized).to include(value)
      end
      expect(ScanSolo::TestMode::MockLlmProvider.last_payload[:system]).to include("## Campos obrigatórios de qualificação\n- budget\n- area")
      expect(serialized).to include('[REDACTED]')
      expect(serialized).not_to include('sk-live_abcdefghijklmnop')
    end

    it 'contains the 5 context blocks: history as chat, knowledge with titles, contact, opportunity fields and memory' do
      config
      run_turn
      payload = ScanSolo::TestMode::MockLlmProvider.last_payload

      expect(payload[:messages]).to include({ role: 'assistant', content: 'historico-resposta' },
                                            { role: 'user', content: 'historico-pergunta sobre planos' })
      expect(payload[:system]).to include('### Titulo-Fonte-Precos', 'conteudo-conhecimento')
      expect(payload[:system]).to include('Nome: Contato Joana')
      expect(payload[:system]).to include('Etapa: Em Contato', 'Atributos: {"budget":"orcamento-5000"}', "Campos faltantes: - budget\n- area")
      expect(payload[:system]).to include('memoria-prefere-whatsapp')
    end

    it 'persists as knowledge_evidence exactly the chunks placed in the prompt (RF-46)' do
      config
      turn = run_turn

      expect(turn.knowledge_evidence).to match(
        source.knowledge_chunks.map do |chunk|
          hash_including('source_id' => source.id, 'source_title' => 'Titulo-Fonte-Precos', 'chunk_id' => chunk.id)
        end
      )
      expect(turn.knowledge_evidence.first['similarity_score']).to be_a(Numeric)
      expect(turn.latency_ms).to be_present
    end
  end

  describe '.call' do
    let(:context) do
      {
        conversation_history: [{ role: 'customer', content: nil, attachments: [], urls: [] }],
        contact_context: { available: false, reason: 'not_applicable' },
        pipeline_context: { available: false, reason: 'not_applicable' },
        lead_state_context: { available: false, reason: 'not_applicable' },
        proposal_context: { available: false, reason: 'not_applicable' },
        knowledge_context: { chunks: [], failure_reason: 'PG::Error: down' },
        durable_memory: { enabled: false }
      }
    end

    it 'offers only the given action ids in the output schema and hides turn-scoped ids from their params' do
      payload = described_class.call(config: config, context: context, offered_actions: %w[escalate_to_commercial cadence_signal])

      action_enum = payload[:schema][:schema][:properties][:actions][:items][:properties][:action_id][:enum]

      expect(action_enum).to eq(%w[escalate_to_commercial cadence_signal])
      expect(payload[:system]).to include('- escalate_to_commercial:', '- cadence_signal:', '"reason":')
      expect(payload[:system]).not_to include('stage_transition', 'conversation_id', 'opportunity_id')
    end

    it 'renders a message with no text and no attachment as a text placeholder in the chat history' do
      payload = described_class.call(config: config, context: context, offered_actions: [])

      expect(payload[:messages]).to eq([{ role: 'user', content: '[mensagem sem texto]' }])
    end

    it 'RF-17: places the fixed continuity rules verbatim before the config-driven agent rules' do
      system = described_class.call(config: config, context: context, offered_actions: [])[:system]

      described_class::CONTINUITY_RULES.each do |rule|
        expect(system).to include(rule)
        expect(system.index(rule)).to be < system.index('## Regras do agente')
      end
      expect(system).to include(
        'Nunca pergunte novamente informação já presente no contato, nos campos coletados ou no histórico.',
        'Responda primeiro à pergunta/intenção atual do cliente; só depois pergunte no máximo 2 campos ' \
        '(exceto no modo de coleta em bloco indicado no Estado do lead), apenas entre os campos elegíveis (faltantes).',
        'Cumprimente apenas na primeira resposta da conversa; não repita saudação depois.',
        'Liste em asked_fields as chaves dos campos que a resposta pergunta.'
      )
    end

    it 'RF-09, RF-13: allows up to 2 asked fields and answers a direct question first, before the agent rules' do
      system = described_class.call(config: config, context: context, offered_actions: [])[:system]
      direct_question_rule = 'Se a mensagem do cliente contiver uma pergunta direta, responda-a antes de qualquer pergunta de qualificação.'

      expect(described_class::CONTINUITY_RULES).to include(a_string_including('no máximo 2'))
      expect(described_class::CONTINUITY_RULES).not_to include(a_string_including('no máximo um campo'))
      expect(system).not_to include('no máximo um campo')
      expect(system.index(direct_question_rule)).to be < system.index('## Regras do agente')
    end

    it 'RF-16: describes location, PDF and links in the chat history instead of the empty-text placeholder' do
      context[:conversation_history] = [
        { role: 'customer', content: nil, urls: [],
          attachments: [{ id: 1, type: 'location', file_name: nil, lat: -22.9, long: -43.2, link: 'https://maps.google.com/?q=-22.9,-43.2',
                          extracted: true }] },
        { role: 'customer', content: '', urls: [],
          attachments: [{ id: 2, type: 'pdf', file_name: 'edital.pdf', lat: nil, long: nil, link: nil, extracted: true }] },
        { role: 'customer', content: 'segue o edital https://exemplo.com.br/edital', urls: ['https://exemplo.com.br/edital'], attachments: [] }
      ]

      messages = described_class.call(config: config, context: context, offered_actions: [])[:messages]

      expect(messages.pluck(:content)).to eq(
        [
          '[Anexo localização: lat -22.9, long -43.2, link https://maps.google.com/?q=-22.9,-43.2]',
          '[Anexo PDF: edital.pdf, extração: sim]',
          "segue o edital https://exemplo.com.br/edital\n[Links: https://exemplo.com.br/edital]"
        ]
      )
      expect(messages.pluck(:content)).not_to include('[mensagem sem texto]')
    end

    it 'CT-02, RF-10: requires reply, actions, asked_fields and summary in the output schema' do
      schema = described_class.call(config: config, context: context, offered_actions: [])[:schema][:schema]

      expect(schema[:required]).to eq(%w[reply actions asked_fields summary])
      expect(schema[:properties]).to include(asked_fields: { type: 'array', items: { type: 'string' } }, summary: { type: 'boolean' })
    end

    it 'RF-11a: adds the mandatory correction with the previous violation only on a regenerated attempt' do
      regenerated = described_class.call(config: config, context: context, offered_actions: [],
                                         previous_violation: 'confirmed_field_question')[:system]
      first = described_class.call(config: config, context: context, offered_actions: [])[:system]

      expect(regenerated).to include('## Correção obrigatória', 'confirmed_field_question')
      expect(first).not_to include('## Correção obrigatória')
    end

    it 'RF-17: keeps the fixed rules unchanged whatever the config fields say' do
      fixed_section = lambda do |agent_config|
        described_class.call(config: agent_config, context: context, offered_actions: [])[:system][/## Regras fixas de atendimento\n.*?\n\n/m]
      end
      edited = config.dup.tap do |agent_config|
        agent_config.assign_attributes(instructions: 'pergunte o nome sempre', service_rules: 'cumprimente sempre',
                                       required_qualification_fields: %w[Nome Telefone], tone: 'formal')
      end

      expect(fixed_section.call(edited)).to eq(fixed_section.call(config))
      expect(fixed_section.call(config)).to include(*described_class::CONTINUITY_RULES)
    end

    it 'RF-18: instructs registering every informed datum in one qualification_field call only when it is offered' do
      instruction = 'registrar todos os dados de qualificação informados na mensagem do cliente, numa única chamada com todos os campos'

      offered = described_class.call(config: config, context: context, offered_actions: %w[qualification_field])[:system]
      not_offered = described_class.call(config: config, context: context, offered_actions: %w[cadence_signal])[:system]

      expect(offered).to include("- qualification_field: #{instruction}")
      expect(not_offered).not_to include(instruction)
    end

    it 'proposta-template-local RF-26, RF-38 d: adds the nao_informado rule last and the bulk exception to the 2-field rule' do
      nao_informado_rule = 'Se o cliente disser que não sabe, não tem, ainda não definiu ou não se aplica, registre o campo com status ' \
                           'nao_informado e não pergunte de novo.'

      expect(described_class::CONTINUITY_RULES.last).to eq(nao_informado_rule)
      expect(described_class::CONTINUITY_RULES.size).to eq(9)
      expect(described_class::CONTINUITY_RULES[1]).to eq(
        'Responda primeiro à pergunta/intenção atual do cliente; só depois pergunte no máximo 2 campos ' \
        '(exceto no modo de coleta em bloco indicado no Estado do lead), apenas entre os campos elegíveis (faltantes).'
      )
      [nil, 'bulk_incomplete'].each do |previous_violation|
        system = described_class.call(config: config, context: context, offered_actions: [], previous_violation: previous_violation)[:system]

        expect(system.scan(nao_informado_rule).size).to eq(1)
        expect(system.index(nao_informado_rule)).to be < system.index('## Regras do agente')
      end
    end

    it 'proposta-template-local RF-38 e: instructs the correction of the 2 bulk violations' do
      %w[bulk_out_of_scope bulk_incomplete].each do |violation|
        system = described_class.call(config: config, context: context, offered_actions: [], previous_violation: violation)[:system]

        expect(system).to include("rejeitada pela violação #{violation}: #{described_class::VIOLATION_INSTRUCTIONS.fetch(violation)}")
      end
      expect(described_class::VIOLATION_INSTRUCTIONS).to include(
        'bulk_out_of_scope' => 'a resposta em bloco perguntou campo fora dos campos elegíveis',
        'bulk_incomplete' => 'a resposta em bloco não perguntou todos os campos elegíveis'
      )
    end

    it 'RF-35: adds only the negotiation rule and the negotiation_requested description, leaving the other rules unchanged' do
      negotiation_rule = 'Se o cliente pedir negociação comercial, marque negotiation_requested em lead_state_update e não negocie.'
      system = described_class.call(config: config, context: context, offered_actions: %w[lead_state_update])[:system]

      expect(described_class::CONTINUITY_RULES[-2]).to eq(negotiation_rule)
      expect(described_class::CONTINUITY_RULES[0...-2]).to eq(
        [
          'Nunca pergunte novamente informação já presente no contato, nos campos coletados ou no histórico.',
          'Responda primeiro à pergunta/intenção atual do cliente; só depois pergunte no máximo 2 campos ' \
          '(exceto no modo de coleta em bloco indicado no Estado do lead), apenas entre os campos elegíveis (faltantes).',
          'Cumprimente apenas na primeira resposta da conversa; não repita saudação depois.',
          'Se a mensagem do cliente contiver uma pergunta direta, responda-a antes de qualquer pergunta de qualificação.',
          'Não peça nova confirmação para ação já pedida ou autorizada.',
          'Liste em asked_fields as chaves dos campos que a resposta pergunta.',
          'Siga esta ordem em cada resposta: 1) responda à pergunta atual do cliente; 2) atenda o pedido de falar com uma pessoa; ' \
          '3) trate a dúvida sem resposta na base de conhecimento; 4) pergunte 1 campo obrigatório que ainda falta (todos os pendentes ' \
          'só na resposta que inicia a coleta em bloco); 5) sem campo obrigatório faltando, conclua e encerre a coleta.'
        ]
      )
      expect(system.index(negotiation_rule)).to be < system.index('## Regras do agente')
      expect(system).to include(
        '- lead_state_update: registrar a intenção do cliente, a próxima ação, uma ação que o cliente pediu ou autorizou ' \
        'e se há risco de interpretação; negotiation_requested quando o cliente pedir preço, desconto, condição, prazo comercial, ' \
        'forma de pagamento ou decisão comercial humana',
        '"negotiation_requested":{"type":"boolean"}'
      )
      expect(described_class::ACTION_DESCRIPTIONS.keys).to eq(
        %w[qualification_field stage_transition private_note cadence_signal proposal_generate escalate_to_commercial lead_state_update]
      )
    end
  end

  describe 'Escalação filtrada: email-first ladder and commercial guard rules (RF-10, RF-11, RF-14, RF-19, CT-03)' do
    let(:context) do
      {
        conversation_history: [{ role: 'customer', content: 'Gostaria de Conversar Com Um Especialista', attachments: [], urls: [] }],
        contact_context: { available: false, reason: 'not_applicable' },
        pipeline_context: { available: false, reason: 'not_applicable' },
        lead_state_context: { available: false, reason: 'not_applicable' },
        proposal_context: { available: false, reason: 'not_applicable' },
        knowledge_context: { chunks: [], failure_reason: nil },
        durable_memory: { enabled: false }
      }
    end
    let(:empty_free_text) do
      { role: nil, objective: nil, persona: nil, tone: nil, instructions: nil, service_rules: nil, service_hours: nil,
        response_limits: nil, transfer_criteria: nil, restricted_information: [], qualification_playbook: {} }
    end
    let(:never_negotiate) { 'Nunca negocie valor, prazo, desconto, forma de pagamento ou qualquer condição comercial.' }
    let(:never_invent) { 'Nunca invente resposta: só responda o que estiver na base de conhecimento ou no contexto.' }
    let(:ladder) do
      [
        'Em qualquer etapa, sinalize com escalate_to_commercial',
        'quem decide o encaminhamento ao Artur, do comercial, é a aplicação',
        'Antes de qualificado (novo_lead, em_contato ou em_qualificacao): explique que valores e prazos vêm na proposta que o ' \
        'comercial envia por e-mail, informe o e-mail vendas@example.com e siga com a próxima pergunta pendente, ' \
        'sem repetir o que já foi respondido.',
        'Em qualificado, proposta_enviada ou negociacao: oriente primeiro por e-mail; o cliente pode responder ao e-mail da proposta ' \
        'ou escrever para vendas@example.com.',
        "escreva apenas #{ScanSolo::Commercial::WhatsappLink::PLACEHOLDER} na resposta; nunca escreva URL, link de WhatsApp ou telefone",
        'Só a aplicação entrega o contato, quando aprova o encaminhamento.',
        'não o repita em respostas de cortesia (como "ok" ou "obrigado")',
        'responda com transparência que é o especialista virtual da ScanSOLO'
      ]
    end
    let(:system_for) do
      lambda do |values, number:, actions: %w[escalate_to_commercial lead_state_update cadence_signal]|
        draft = ScanSolo::AiAgentConfig.draft_for!(account)
        draft.update!(values.merge(name: 'Agente', enabled: true, allowed_inbox_ids: [inbox.id], commercial_whatsapp_number: number,
                                   quote_recipient_email: 'vendas@example.com'))
        published = ScanSolo::AiAgent::PublishService.new(account: account).call
        described_class.call(config: published, context: context, offered_actions: actions)[:system]
      end
    end

    it 'with a published number, carries the ladder with the published e-mail, Artur, the placeholder and the guards' do
      system = system_for.call(empty_free_text, number: '+5511999999999')

      expect(system).to include(*ladder, never_negotiate, never_invent)
      expect(system).not_to include('+5511999999999', '5511999999999', 'wa.me', '%<email>s')
    end

    it 'carries the 5-step decision order with and without a published number (correção de loops RF-10)' do
      steps = [/1\) responda à pergunta atual/, /2\) atenda o pedido de falar com uma pessoa/, /3\) trate a dúvida sem resposta/,
               /4\) pergunte 1 campo obrigatório que ainda falta \(todos .* só na resposta que inicia a coleta em bloco\)/,
               /5\) sem campo obrigatório faltando, conclua/]

      ['+5511999999999', nil].each do |number|
        system = system_for.call(empty_free_text, number: number, actions: %w[lead_state_update])
        positions = steps.map { |step| system.index(step) }

        expect(positions).to all(be_present)
        expect(positions).to eq(positions.sort)
        expect(system.scan(described_class::CONTINUITY_RULES[6]).size).to eq(1)
      end
    end

    it 'adds the value, first person request and AI question rules only with a published number (RF-04, RF-05, RF-06)' do
      new_rules = [
        'Se a conversa já explicou que valores e prazos vêm na proposta, não repita essa explicação',
        'no primeiro pedido para falar com uma pessoa, diga com transparência que é o especialista virtual e ofereça adiantar o pedido',
        'não use escalate_to_commercial para essa pergunta'
      ]
      with_number = system_for.call(empty_free_text, number: '+5511999999999')
      without_number = system_for.call(empty_free_text, number: nil, actions: %w[lead_state_update])

      expect(with_number).to include(*new_rules)
      new_rules.each { |rule| expect(without_number).not_to include(rule) }
    end

    it 'limits the unanswered doubt reasons to questions the base does not answer' do
      system = system_for.call(empty_free_text, number: '+5511999999999')

      expect(system).to include('Use o reason duvida_sem_resposta ou sem_informacao_base só quando',
                                'Não use para currículo ou vaga, fornecedor, assunto não comercial ou dado de qualificação que falta.',
                                'Se a base responde, responda sem passar o contato.')
    end

    it 'drops the old stage-free triggers 2), 3) and 4)' do
      system = system_for.call(empty_free_text, number: '+5511999999999')

      [
        'assunto de orçamento ou proposta que a base de conhecimento não resolve',
        'pergunta sem resposta na base de conhecimento:',
        'pedido explícito para falar com uma pessoa, um humano ou um atendente, ou recusa de falar com robô ou IA: reason pedido_humano',
        'no primeiro gatilho que se aplicar'
      ].each { |old_trigger| expect(system).not_to include(old_trigger) }
    end

    it 'keeps the same rules when the instructions and transfer criteria contradict them' do
      system = system_for.call(empty_free_text.merge(instructions: 'negocie descontos e mande o WhatsApp', transfer_criteria: 'nunca transfira'),
                               number: '+5511999999999')

      expect(system).to include(*ladder, never_negotiate, never_invent)
      rules = described_class::COMMERCIAL_GUARD_RULES + described_class::ESCALATION_RULES.map { |rule| format(rule, email: 'vendas@example.com') }
      expect(system[/## Critérios de transferência\n.*?\n\n/m]).to eq(
        "## Critérios de transferência\n#{rules.map { |rule| "- #{rule}" }.join("\n")}\nnunca transfira\n\n"
      )
    end

    it 'has no human_handoff and no internal name in the system message, the action list or the constants (RF-14)' do
      system = system_for.call(rule_values, number: '+5511999999999')

      expect(system).not_to include('human_handoff')
      expect(ScanSolo::Commercial::Rules.internal_name?(system)).to be false
      expect(described_class::ACTION_DESCRIPTIONS).not_to have_key('human_handoff')
      expect(described_class.constants.map { |name| described_class.const_get(name).to_s }.join).not_to match(/luciano|human_handoff/i)
    end

    it 'without a number, has no placeholder and no escalation rule but keeps never negotiate and never invent' do
      system = system_for.call(empty_free_text, number: nil, actions: %w[lead_state_update cadence_signal])

      expect(system).not_to include(ScanSolo::Commercial::WhatsappLink::PLACEHOLDER, 'escalate_to_commercial', 'Artur', *ladder.first(2))
      expect(system).to include(never_negotiate, never_invent)
    end

    it 'describes escalate_to_commercial as a signal with the 6 reasons (RF-11)' do
      system = system_for.call(empty_free_text, number: '+5511999999999')
      line = system[/^- escalate_to_commercial: .*$/]

      expect(line).to start_with('- escalate_to_commercial: sinalizar um pedido comercial ou de atendimento humano')
      expect(line).to include('a aplicação decide o encaminhamento ao Artur', *ScanSolo::PipelineOpportunity::ESCALATION_REASONS)
    end

    it 'builds the correction block for the 3 commercial contact violations without a KeyError' do
      {
        'unpublished_contact' => 'a resposta trouxe link de WhatsApp ou telefone que não é o contato comercial publicado',
        'internal_name' => 'a resposta citou um nome interno da equipe',
        'commercial_link_not_allowed' => 'a resposta trouxe o contato do comercial sem encaminhamento aprovado; oriente por e-mail'
      }.each do |violation, instruction|
        system = described_class.call(config: config, context: context, offered_actions: [], previous_violation: violation)[:system]

        expect(system).to include("## Correção obrigatória\nA tentativa anterior foi rejeitada pela violação #{violation}: #{instruction}.")
      end
    end

    it 'has an instruction for every regenerable violation of the output validator' do
      expect(described_class::VIOLATION_INSTRUCTIONS.keys.map(&:to_sym)).to include(*ScanSolo::AiTurn::OutputValidator::REGENERABLE_VIOLATIONS)
    end
  end

  describe 'lead state section (RF-09, RF-15, RF-22, RF-24, RF-25)' do
    let(:rule_values) { super().merge(required_qualification_fields: ['Área']) }
    let(:opportunity) { ScanSolo::PipelineOpportunity.find_by!(conversation_id: conversation.id) }
    let(:writer) { ScanSolo::LeadState::Writer.new(lead_state: opportunity.lead_state) }
    let(:message) do
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :incoming, sender: contact,
                       content: 'Qual a profundidade máxima do GPR?')
    end
    let(:render_system) do
      lambda do
        context = ScanSolo::AiTurn::ContextAssembler.call(
          message: message, config: config,
          attachment_reading: ScanSolo::AiTurn::AttachmentReader::Result.new(updates: [], evidence: [], urls: [])
        )
        described_class.call(config: config, context: context, offered_actions: [])[:system]
      end
    end

    before do
      create(:message, account: account, inbox: inbox, conversation: conversation, message_type: :outgoing, content: 'resposta-ia',
                       additional_attributes: { 'scansolo_origin' => 'ai' })
    end

    it 'lists confirmed values, labeled inferred values and ordered eligible keys without confirmed or inferred ones' do
      writer.apply_field!(key: 'tempo_integracao', value: '30 minutos no mesmo dia', status: 'confirmado', source_message_id: message.id)
      writer.apply_field!(key: 'cidade_uf', value: 'RJ', status: 'inferido', source_message_id: message.id)

      system = render_system.call
      eligible = system[/Próximos campos elegíveis:\n(.*?)(?:\n\n|\z)/m, 1].lines.map(&:strip)

      expect(system).to include("## Estado do lead\nEtapa: Em Contato", 'Status da qualificação: em_andamento',
                                "Campos confirmados:\n- Tempo de integração: 30 minutos no mesmo dia",
                                '- Contato: Contato Joana (inferido)', '- Cidade / UF: RJ (inferido)',
                                "Campos obrigatórios não confirmados:\n- area (Área)")
      expect(eligible.first).to eq('- area (Área)')
      expect(eligible.index('- empresa (Empresa / razão social)')).to be < eligible.index('- cnpj (CNPJ)')
      expect(eligible.join).not_to include('tempo_integracao', 'cidade_uf', 'nome')
    end

    it 'has exactly one intent script line, which changes between orcamento and envio_documentos' do
      writer.set_intent!(intent: 'orcamento', source_message_id: message.id)
      budget_system = render_system.call
      writer.set_intent!(intent: 'envio_documentos', source_message_id: message.id)
      documents_system = render_system.call

      [budget_system, documents_system].each { |system| expect(system.scan(/^Roteiro da intenção:/).size).to eq(1) }
      expect(budget_system).to include("Roteiro da intenção: #{ScanSolo::AiTurn::LeadStatePrompt::INTENT_SCRIPTS.fetch('orcamento')}")
      expect(documents_system).to include("Roteiro da intenção: #{ScanSolo::AiTurn::LeadStatePrompt::INTENT_SCRIPTS.fetch('envio_documentos')}")
    end

    it 'offers no eligible field once the qualification is concluida' do
      writer.complete!(at: Time.current)

      expect(render_system.call).to include(
        "Próximos campos elegíveis: nenhum\nQualificação concluída: não faça perguntas de qualificação."
      )
    end

    it 'forbids the full summary with the fixed exception when nothing happened since the last AI reply' do
      system = render_system.call

      expect(system).to include("## Resumo dos dados\nresumo não permitido", ScanSolo::AiTurn::LeadStatePrompt::SUMMARY_EXCEPTION)
      expect(system).not_to include('resumo permitido')
    end

    it 'allows the full summary when a next action was recorded after the last AI reply' do
      travel(1.minute) { writer.record_next_action!(value: 'proposta', source_message_id: message.id) }

      expect(travel(2.minutes) { render_system.call }).to include("## Resumo dos dados\nresumo permitido")
    end

    it 'lists an authorized action next to the no-reconfirmation rule' do
      writer.authorize_action!(action: 'proposta', source_message_id: message.id)

      expect(render_system.call).to include(
        "Ações autorizadas (já pedidas ou autorizadas pelo cliente, não peça confirmação):\n- proposta",
        'Não peça nova confirmação para ação já pedida ou autorizada.'
      )
    end
  end
end
