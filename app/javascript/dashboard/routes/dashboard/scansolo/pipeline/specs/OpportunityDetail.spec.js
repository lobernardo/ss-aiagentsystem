import { mount, flushPromises, enableAutoUnmount } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { createStore } from 'vuex';
import { withFullI18n } from 'test-i18n';
import { useAlert } from 'dashboard/composables';
import ScanSoloPipelineOpportunitiesAPI from 'dashboard/api/scansoloPipelineOpportunities';
import OpportunityDetail from '../OpportunityDetail.vue';

vi.mock('dashboard/api/scansoloPipelineOpportunities', () => ({
  default: {
    show: vi.fn(),
    resendQuoteRequest: vi.fn(),
    updateLeadEmail: vi.fn(),
    markHandledManually: vi.fn(),
  },
}));

vi.mock('dashboard/composables', () => ({ useAlert: vi.fn() }));

const push = vi.fn();
vi.mock('vue-router', () => ({
  useRoute: () => ({
    params: { accountId: 1, opportunityId: 7 },
  }),
  useRouter: () => ({ push }),
}));

withFullI18n();
enableAutoUnmount(afterEach);

const ISO_PATTERN = /\d{4}-\d{2}-\d{2}T/;

const seededOpportunity = {
  id: 7,
  account_id: 1,
  contact_id: 3,
  contact_name: 'Ada Lovelace',
  conversation_id: 9,
  owner_id: 42,
  stage: 'em_qualificacao',
  last_customer_interaction_at: '2026-01-01T10:00:00Z',
  next_follow_up_at: null,
  stage_history: [
    {
      id: 1,
      from_stage: 'novo_lead',
      to_stage: 'em_contato',
      actor_type: null,
      actor_id: null,
      created_at: '2026-01-01T08:00:00Z',
    },
    {
      id: 2,
      from_stage: 'em_contato',
      to_stage: 'em_qualificacao',
      actor_type: 'User',
      actor_id: 5,
      created_at: '2026-01-01T09:00:00Z',
    },
  ],
};

const mountDetail = ({ role = 'administrator' } = {}) =>
  mount(OpportunityDetail, {
    global: {
      plugins: [
        createStore({
          getters: {
            getCurrentRole: () => role,
            getCurrentUser: () => ({ id: 1 }),
            'agents/getAgents': () => [{ id: 42, name: 'Carla Vendas' }],
          },
          actions: { 'agents/get': vi.fn() },
        }),
      ],
    },
  });

describe('OpportunityDetail', () => {
  beforeEach(() => {
    setActivePinia(createPinia());
    vi.clearAllMocks();
    ScanSoloPipelineOpportunitiesAPI.show.mockResolvedValue({
      data: seededOpportunity,
    });
  });

  it('shows a chronological stage-history list matching the seeded PipelineStageEvent records', async () => {
    const wrapper = mountDetail();
    await flushPromises();

    expect(ScanSoloPipelineOpportunitiesAPI.show).toHaveBeenCalledWith(7);
    const items = wrapper.findAll('[data-testid="opportunity-history-item"]');
    expect(items).toHaveLength(2);
    expect(items[0].find('[data-testid="history-from-stage"]').text()).toBe(
      'Novo Lead'
    );
    expect(items[0].find('[data-testid="history-to-stage"]').text()).toBe(
      'Em Contato'
    );
    expect(items[1].find('[data-testid="history-from-stage"]').text()).toBe(
      'Em Contato'
    );
    expect(items[1].find('[data-testid="history-to-stage"]').text()).toBe(
      'Em Qualificação'
    );
    expect(
      items[0].find('[data-testid="history-created-at"]').attributes('title')
    ).toBe('01/01/2026 08:00');
  });

  it('shows the related contact and navigates to the related conversation', async () => {
    const wrapper = mountDetail();
    await flushPromises();

    expect(
      wrapper.find('[data-testid="opportunity-contact-name"]').text()
    ).toBe('Ada Lovelace');
    expect(wrapper.find('[data-testid="opportunity-stage"]').text()).toContain(
      'Em Qualificação'
    );

    await wrapper
      .find('[data-testid="opportunity-conversation-link"]')
      .trigger('click');

    expect(push).toHaveBeenCalledWith({
      name: 'inbox_conversation',
      params: { accountId: 1, conversation_id: 9 },
    });
  });

  it('shows an empty state when no stage history exists yet', async () => {
    ScanSoloPipelineOpportunitiesAPI.show.mockResolvedValue({
      data: { ...seededOpportunity, stage_history: [] },
    });

    const wrapper = mountDetail();
    await flushPromises();

    expect(
      wrapper.find('[data-testid="opportunity-history-empty"]').exists()
    ).toBe(true);
    expect(
      wrapper.find('[data-testid="opportunity-history-list"]').exists()
    ).toBe(false);
  });

  it('hides owner id and ISO timestamps from agents and shows them to admins collapsed', async () => {
    const agentView = mountDetail({ role: 'agent' });
    await flushPromises();
    expect(agentView.html()).not.toMatch(ISO_PATTERN);
    expect(agentView.find('[data-testid="technical-details"]').exists()).toBe(
      false
    );

    const adminView = mountDetail();
    await flushPromises();
    const details = adminView.find('[data-testid="technical-details"]');
    expect(details.attributes('open')).toBeUndefined();
    expect(details.text()).toContain('42');
    expect(details.text()).toMatch(ISO_PATTERN);
  });

  it('renders the loading and error states (UI-09)', async () => {
    ScanSoloPipelineOpportunitiesAPI.show.mockReturnValueOnce(
      new Promise(() => {})
    );
    const loading = mountDetail();
    await flushPromises();
    expect(loading.find('[data-testid="list-state-loading"]').exists()).toBe(
      true
    );

    ScanSoloPipelineOpportunitiesAPI.show.mockRejectedValueOnce(
      new Error('boom')
    );
    const failed = mountDetail();
    await flushPromises();
    expect(failed.find('[data-testid="list-state-error"]').exists()).toBe(true);
  });

  describe('UI-04 / UI-07: lead screen', () => {
    const field = (key, label, value, status) => ({
      key,
      label,
      value,
      status,
      classification: 'obrigatorio',
    });

    const leadShow = {
      ...seededOpportunity,
      lead_source: 'manual',
      company: 'Solar Ltda',
      service: 'Georradar',
      city_uf: null,
      ai_control_state: 'ai_active',
      quote_request_status: 'replied',
      proposal_status: 'generated',
      lead_state: {
        blocks: {
          identificacao: [
            field('nome', 'Contato', 'Ada Lovelace', 'confirmado'),
            field(
              'empresa',
              'Empresa / razão social',
              'Solar Ltda',
              'inferido'
            ),
          ],
          servico: [
            field('tipo_servico', 'Tipo de serviço', 'Georradar', 'confirmado'),
            field('tecnologia', 'Tecnologia', null, 'faltante'),
          ],
          local: [field('cidade_uf', 'Cidade / UF', null, 'faltante')],
        },
      },
      quote_request: {
        id: 3,
        status: 'replied',
        sent_at: '2026-01-02T10:00:00Z',
        replied_at: '2026-01-03T15:30:00Z',
        email_conversation_id: 77,
      },
      proposal: {
        version_number: 2,
        proposal_number: 'SS-2026-0042',
        status: 'generated',
        value: '15000.0',
        currency: 'BRL',
        valid_until: '2026-02-15',
        document_url: 'https://chat.test/rails/active_storage/proposal.pdf',
        failure_reason: null,
      },
      initial_template_failure: null,
      quote_request_resend_available: false,
    };

    const mountShow = async (overrides = {}, options = {}) => {
      ScanSoloPipelineOpportunitiesAPI.show.mockResolvedValue({
        data: { ...leadShow, ...overrides },
      });
      const wrapper = mountDetail(options);
      await flushPromises();
      return wrapper;
    };

    const sectionKeys = (wrapper, status) =>
      wrapper
        .findAll(
          `[data-testid="qualification-${status}"] [data-testid="qualification-field"]`
        )
        .map(item => item.attributes('data-field-key'));

    it('groups the lead-state fields into Coletado, A confirmar and Faltante (RF-45)', async () => {
      const wrapper = await mountShow();

      expect(sectionKeys(wrapper, 'confirmado')).toEqual([
        'nome',
        'tipo_servico',
      ]);
      expect(sectionKeys(wrapper, 'inferido')).toEqual(['empresa']);
      expect(sectionKeys(wrapper, 'faltante')).toEqual([
        'tecnologia',
        'cidade_uf',
      ]);
      expect(
        wrapper.find('[data-testid="qualification-confirmado"] h4').text()
      ).toBe('Coletado');
      expect(
        wrapper.find('[data-testid="qualification-inferido"] h4').text()
      ).toBe('A confirmar');
      expect(
        wrapper.find('[data-testid="qualification-faltante"] h4').text()
      ).toBe('Faltante');
      expect(
        wrapper.find('[data-testid="qualification-confirmado"]').text()
      ).toContain('Tipo de serviço: Georradar');
    });

    it('groups a nao_informado field under "Não informado pelo cliente" without the lead words (UI-03)', async () => {
      const wrapper = await mountShow({
        lead_state: {
          blocks: {
            escopo: [
              field(
                'profundidade',
                'Profundidade de investigação',
                'não sei',
                'nao_informado'
              ),
            ],
          },
        },
      });

      const group = wrapper.find('[data-testid="qualification-nao_informado"]');
      expect(group.find('h4').text()).toBe('Não informado pelo cliente');
      expect(sectionKeys(wrapper, 'nao_informado')).toEqual(['profundidade']);
      expect(group.find('[data-testid="qualification-field"]').text()).toBe(
        'Profundidade de investigação: Não informado pelo cliente'
      );
      expect(wrapper.html()).not.toContain('não sei');
    });

    it('shows origin, owner, quote request and the generated proposal with value and validity', async () => {
      const wrapper = await mountShow();

      expect(
        wrapper.find('[data-testid="opportunity-lead-source"]').text()
      ).toBe('Origem: Comercial');
      expect(wrapper.find('[data-testid="opportunity-owner"]').text()).toBe(
        'Responsável: Carla Vendas'
      );
      expect(wrapper.find('[data-testid="quote-request-status"]').text()).toBe(
        'Status do orçamento: Orçamento recebido'
      );
      expect(
        wrapper
          .find('[data-testid="quote-request-sent-at"]')
          .attributes('title')
      ).toBe('02/01/2026 10:00');
      expect(
        wrapper
          .find('[data-testid="quote-request-replied-at"]')
          .attributes('title')
      ).toBe('03/01/2026 15:30');
      expect(wrapper.find('[data-testid="proposal-version"]').text()).toBe(
        'Versão: 2'
      );
      expect(wrapper.find('[data-testid="proposal-number"]').text()).toBe(
        'Número: SS-2026-0042'
      );
      expect(wrapper.find('[data-testid="proposal-status"]').text()).toBe(
        'Status da proposta: Gerada'
      );
      expect(wrapper.find('[data-testid="proposal-value"]').text()).toMatch(
        /^Valor: R\$\s15\.000,00$/
      );
      expect(wrapper.find('[data-testid="proposal-valid-until"]').text()).toBe(
        'Validade: 15/02/2026'
      );
      expect(
        wrapper
          .find('[data-testid="proposal-document-link"]')
          .attributes('href')
      ).toBe(leadShow.proposal.document_url);
    });

    it('reads "Não informada" for an empty origin and hides value/validity while generating', async () => {
      const wrapper = await mountShow({
        lead_source: null,
        proposal: { ...leadShow.proposal, status: 'generating' },
      });

      expect(
        wrapper.find('[data-testid="opportunity-lead-source"]').text()
      ).toBe('Origem: Não informada');
      expect(wrapper.find('[data-testid="proposal-value"]').exists()).toBe(
        false
      );
      expect(
        wrapper.find('[data-testid="proposal-valid-until"]').exists()
      ).toBe(false);
    });

    it('shows the empty quote and proposal states', async () => {
      const wrapper = await mountShow({ quote_request: null, proposal: null });

      expect(wrapper.find('[data-testid="quote-request-none"]').text()).toBe(
        'Nenhuma solicitação de orçamento.'
      );
      expect(wrapper.find('[data-testid="proposal-none"]').text()).toBe(
        'Nenhuma proposta gerada.'
      );
    });

    it('shows the initial template failure reason and status, and hides it when null (RF-08)', async () => {
      const failed = await mountShow({
        initial_template_failure: {
          reason: 'template_paused',
          status: 'blocked',
          occurred_at: '2026-01-01T08:00:00Z',
        },
      });

      expect(
        failed.find('[data-testid="initial-template-failure-reason"]').text()
      ).toBe('Motivo: Modelo pausado pela Meta');
      expect(
        failed.find('[data-testid="initial-template-failure-status"]').text()
      ).toBe('Status: Bloqueada');

      const clean = await mountShow();
      expect(
        clean.find('[data-testid="initial-template-failure"]').exists()
      ).toBe(false);
    });

    it('lets an administrator resend the quote request and reloads the show', async () => {
      ScanSoloPipelineOpportunitiesAPI.resendQuoteRequest.mockResolvedValue({
        data: { quote_request_id: 3, status: 'awaiting_reply' },
      });
      const wrapper = await mountShow({ quote_request_resend_available: true });
      ScanSoloPipelineOpportunitiesAPI.show.mockClear();

      const button = wrapper.find(
        '[data-testid="resend-quote-request-button"]'
      );
      expect(button.text()).toBe('Reenviar solicitação de orçamento');
      await button.trigger('click');
      await flushPromises();

      expect(
        ScanSoloPipelineOpportunitiesAPI.resendQuoteRequest
      ).toHaveBeenCalledWith(7);
      expect(useAlert).toHaveBeenCalledWith(
        'Solicitação de orçamento reenviada.'
      );
      expect(ScanSoloPipelineOpportunitiesAPI.show).toHaveBeenCalledWith(7);
    });

    it('hides the resend action from non-admins and when it is not available', async () => {
      const agent = await mountShow(
        { quote_request_resend_available: true },
        { role: 'agent' }
      );
      expect(
        agent.find('[data-testid="resend-quote-request-button"]').exists()
      ).toBe(false);

      const unavailable = await mountShow({
        quote_request_resend_available: false,
      });
      expect(
        unavailable.find('[data-testid="resend-quote-request-button"]').exists()
      ).toBe(false);
    });

    it('shows the i18n message of a 422 quote_request_closed', async () => {
      ScanSoloPipelineOpportunitiesAPI.resendQuoteRequest.mockRejectedValue({
        response: { status: 422, data: { error: 'quote_request_closed' } },
      });
      const wrapper = await mountShow({ quote_request_resend_available: true });

      await wrapper
        .find('[data-testid="resend-quote-request-button"]')
        .trigger('click');
      await flushPromises();

      expect(useAlert).toHaveBeenCalledWith(
        'O orçamento desta oportunidade já foi respondido; não há solicitação para reenviar.'
      );
    });

    it('renders only translated text, never raw i18n keys', async () => {
      const wrapper = await mountShow({
        quote_request_resend_available: true,
        initial_template_failure: {
          reason: 'external_error',
          status: 'failed',
          occurred_at: '2026-01-01T08:00:00Z',
        },
      });

      expect(wrapper.text()).not.toContain('SCANSOLO.');
    });
  });
  describe('UI-02: lead e-mail and proposal status', () => {
    const mountWith = async overrides => {
      ScanSoloPipelineOpportunitiesAPI.show.mockResolvedValue({
        data: { ...seededOpportunity, ...overrides },
      });
      const wrapper = mountDetail();
      await flushPromises();
      return wrapper;
    };

    const editAndSave = async (wrapper, email) => {
      await wrapper
        .find('[data-testid="lead-email-edit-button"]')
        .trigger('click');
      await wrapper.find('[data-testid="lead-email-input"]').setValue(email);
      await wrapper.find('[data-testid="lead-email-form"]').trigger('submit');
      await flushPromises();
    };

    it('shows the lead e-mail without the missing notice', async () => {
      const wrapper = await mountWith({ lead_email: 'ada@empresa.com.br' });

      expect(wrapper.find('[data-testid="lead-email-value"]').text()).toBe(
        'ada@empresa.com.br'
      );
      expect(
        wrapper.find('[data-testid="lead-email-missing-notice"]').exists()
      ).toBe(false);
    });

    it('shows the missing notice without a lead e-mail (RF-08)', async () => {
      const wrapper = await mountWith({ lead_email: null });

      expect(
        wrapper.find('[data-testid="lead-email-missing-notice"]').text()
      ).toContain('Falta o e-mail do lead');
    });

    it('saves the e-mail with 1 PATCH and hides the notice on success (RF-09)', async () => {
      ScanSoloPipelineOpportunitiesAPI.updateLeadEmail.mockResolvedValue({
        data: { ...seededOpportunity, lead_email: 'ada@empresa.com.br' },
      });
      const wrapper = await mountWith({ lead_email: null });

      await editAndSave(wrapper, 'ada@empresa.com.br');

      expect(
        ScanSoloPipelineOpportunitiesAPI.updateLeadEmail
      ).toHaveBeenCalledTimes(1);
      expect(
        ScanSoloPipelineOpportunitiesAPI.updateLeadEmail
      ).toHaveBeenCalledWith(7, 'ada@empresa.com.br');
      expect(
        wrapper.find('[data-testid="lead-email-missing-notice"]').exists()
      ).toBe(false);
      expect(wrapper.find('[data-testid="lead-email-value"]').text()).toBe(
        'ada@empresa.com.br'
      );
      expect(useAlert).toHaveBeenCalledWith('E-mail do lead atualizado.');
    });

    it('shows the i18n message of a 422 invalid_email and keeps the form open', async () => {
      ScanSoloPipelineOpportunitiesAPI.updateLeadEmail.mockRejectedValue({
        response: { status: 422, data: { error: 'invalid_email' } },
      });
      const wrapper = await mountWith({ lead_email: null });

      await editAndSave(wrapper, 'x@');

      expect(wrapper.find('[data-testid="lead-email-error"]').text()).toBe(
        'Informe um e-mail válido.'
      );
      expect(wrapper.find('[data-testid="lead-email-form"]').exists()).toBe(
        true
      );
      expect(
        wrapper.find('[data-testid="lead-email-missing-notice"]').exists()
      ).toBe(true);
    });

    it('shows the i18n message of a 422 contact_conflict', async () => {
      ScanSoloPipelineOpportunitiesAPI.updateLeadEmail.mockRejectedValue({
        response: { status: 422, data: { error: 'contact_conflict' } },
      });
      const wrapper = await mountWith({ lead_email: null });

      await editAndSave(wrapper, 'outro@empresa.com.br');

      expect(wrapper.find('[data-testid="lead-email-error"]').text()).toBe(
        'Este e-mail já pertence a outro contato da conta.'
      );
    });

    it('shows "Aguardando aprovação" for an awaiting_approval proposal', async () => {
      const wrapper = await mountWith({
        commercial_status: 'proposta_em_aprovacao',
        proposal_status: 'awaiting_approval',
        proposal: {
          version_number: 1,
          status: 'awaiting_approval',
          value: '15000.0',
          currency: 'BRL',
          rejection_reason: null,
        },
      });

      expect(wrapper.find('[data-testid="proposal-status"]').text()).toBe(
        'Status da proposta: Aguardando aprovação'
      );
      expect(
        wrapper.find('[data-testid="opportunity-commercial-status"]').text()
      ).toBe('Proposta em aprovação');
    });

    it('shows "Rejeitada" with the rejection reason for a rejected proposal', async () => {
      const wrapper = await mountWith({
        commercial_status: 'aguardando_artur',
        proposal_status: 'rejected',
        proposal: {
          version_number: 1,
          status: 'rejected',
          value: '15000.0',
          currency: 'BRL',
          rejection_reason: 'Valor acima do combinado',
        },
      });

      expect(wrapper.find('[data-testid="proposal-status"]').text()).toBe(
        'Status da proposta: Rejeitada'
      );
      expect(
        wrapper.find('[data-testid="proposal-rejection-reason"]').text()
      ).toBe('Motivo da rejeição: Valor acima do combinado');
      expect(
        wrapper.find('[data-testid="opportunity-commercial-status"]').text()
      ).toBe('Entregue ao comercial');
    });
  });
  describe('UI-07 / UI-08: commercial status, forwarding date and manual action', () => {
    const mountWith = async overrides => {
      ScanSoloPipelineOpportunitiesAPI.show.mockResolvedValue({
        data: { ...seededOpportunity, ...overrides },
      });
      const wrapper = mountDetail();
      await flushPromises();
      return wrapper;
    };

    const commercialStatus = wrapper =>
      wrapper.find('[data-testid="opportunity-commercial-status"]');
    const forwardedAt = wrapper =>
      wrapper.find('[data-testid="opportunity-commercial-forwarded-at"]');

    it('labels proposta_enviada_manual from commercial_status, ignoring the raw statuses', async () => {
      const wrapper = await mountWith({
        commercial_status: 'proposta_enviada_manual',
        quote_request_status: 'handled_manually',
        proposal_status: null,
        quote_request: {
          id: 3,
          status: 'handled_manually',
          sent_at: '2026-01-02T10:00:00Z',
          replied_at: null,
          email_conversation_id: 77,
        },
      });

      expect(commercialStatus(wrapper).text()).toBe(
        'Proposta enviada manualmente'
      );
      expect(wrapper.find('[data-testid="quote-request-status"]').text()).toBe(
        'Status do orçamento: Proposta enviada manualmente'
      );
    });

    it('labels escalado_wa as forwarded to Artur over WhatsApp', async () => {
      const wrapper = await mountWith({ commercial_status: 'escalado_wa' });

      expect(commercialStatus(wrapper).text()).toBe(
        'Encaminhado ao Artur (WhatsApp)'
      );
    });

    it('shows "Encaminhado ao Artur em <data>" only when commercial_forwarded_at is set', async () => {
      const forwarded = await mountWith({
        commercial_status: 'aguardando_artur',
        commercial_forwarded_at: '2026-01-02T10:00:00Z',
      });
      expect(forwardedAt(forwarded).text()).toBe(
        'Encaminhado ao Artur em 02/01/2026 10:00'
      );

      const notForwarded = await mountWith({
        commercial_status: 'nao_encaminhado',
        commercial_forwarded_at: null,
      });
      expect(forwardedAt(notForwarded).exists()).toBe(false);
    });

    it('updates the detail with the CT-03 response after confirming', async () => {
      ScanSoloPipelineOpportunitiesAPI.markHandledManually.mockResolvedValue({
        data: {
          ...seededOpportunity,
          stage: 'proposta_enviada',
          commercial_status: 'proposta_enviada_manual',
        },
      });
      const wrapper = await mountWith({
        stage: 'qualificado',
        commercial_status: 'aguardando_artur',
      });

      await wrapper
        .find('[data-testid="mark-handled-manually-button"]')
        .trigger('click');
      await wrapper
        .find('[data-testid="confirm-dialog-confirm"]')
        .trigger('click');
      await flushPromises();

      expect(
        ScanSoloPipelineOpportunitiesAPI.markHandledManually
      ).toHaveBeenCalledWith(7);
      expect(commercialStatus(wrapper).text()).toBe(
        'Proposta enviada manualmente'
      );
      expect(
        wrapper.find('[data-testid="mark-handled-manually-button"]').exists()
      ).toBe(false);
    });
  });
});
