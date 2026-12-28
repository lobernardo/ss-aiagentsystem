# Correção dos loops de qualificação e do texto fixo de valores

> Input para `/bc-harness:plan`. Feature: `scansolo-correcao-loops-qualificacao`. Base: `feat/scansolo-escalacao-filtrada` @ `adfaba99b0` (= produção, confirmado em 28/12/2026).
> Evidência: leitura de produção em 28/12/2026 (113 leads) e código do mesmo commit. Repo público: não colocar telefone, e-mail ou nome de cliente em specs ou fixtures.
> RF-05 segue a recomendação apresentada ao Leo em 28/12, sem objeção dele. RF-09 foi pedido por ele na mesma data.

## Problema
1. **Campo inferido trava a conclusão.** `FieldResolver::SATISFIED_STATUSES` aceita só `confirmado`/`nao_informado`; `Projection#eligible_keys` só oferece campos `faltante`. Um obrigatório `inferido` não conclui e nunca é perguntado (3 leads).
2. **E-mail no campo errado.** O modelo grava em `email_envio_proposta`; o obrigatório `email` fica `faltante` (2 leads).
3. **Interrogatório de complementares.** `eligible_keys` inclui os complementares quando não há obrigatório `faltante`; o fallback `qualification.fallback_reply.ask` pergunta um por mensagem. Um lead recebeu 15 dessas perguntas e outro 12.
4. **Texto fixo repetido.** Antes de `qualificado`, qualquer `escalate_to_commercial` vira `etapa_nao_qualificada`, e `AttemptRunner#reply_before_qualified!` troca a resposta por `email_first.before_qualified_ask`, sem limite e sem olhar o motivo. 29 mensagens em 15 leads desde 17/11, inclusive para "falar com atendente", "é uma IA?" e respostas de coleta.
5. **Falha de entrega invisível.** `PeriodSummary` conta como respondido o lead cuja única resposta tem status `failed`.

## Requisitos
- **RF-01** Obrigatório `inferido` com valor conta como satisfeito para concluir. No e-mail ao comercial sai com "(a confirmar)".
- **RF-02** `email` é satisfeito por `email_envio_proposta` confirmado quando `email` está vazio. Nunca sobrescrever um `email` existente.
- **RF-03** Sem obrigatório `faltante`, a qualificação conclui no mesmo turno. Complementares nunca são perguntados pelo fallback; o que o lead informar espontaneamente continua sendo gravado.
- **RF-04** O texto `email_first.before_qualified*` só substitui a resposta quando o motivo for de preço, prazo ou negociação, e no máximo 1 vez por conversa. Nas demais vezes vale a resposta do modelo, com as guardas atuais (sem preço, sem link não autorizado).
- **RF-05** Pedido explícito de pessoa (`pedido_humano`) antes de `qualificado`: no 1º pedido, responder com transparência e tentar a coleta uma vez; no 2º, aprovar o encaminhamento ao Artur pelo caminho atual (link e e-mail de aviso). Altera a regra da escalação filtrada.
- **RF-06** Pergunta "é uma IA/pessoa?" nunca é tratada como pedido de humano nem comercial; o agente responde que é o especialista virtual.
- **RF-07** Nenhuma mensagem fixa idêntica pode sair duas vezes seguidas na mesma conversa.
- **RF-08** O relatório passa a separar "respondido" de "resposta não entregue", e a falha de entrega de uma resposta da IA gera nota privada na conversa.
- **RF-09** Trava de destinatário em `Quote::EmailThread.post!`: To precisa ser o `quote_recipient_email` publicado e sem CC. Única exceção: `scansolo_origin = proposal_email` com versão aprovada por humano, para o e-mail do contato. Qualquer outro destino falha fechado, com auditoria e sem envio. Hoje o comportamento já é esse, mas por convenção, sem trava.
- **RF-10** Ordem de decisão do turno: responder a pergunta atual → atender pedido de pessoa → tratar dúvida sem resposta → perguntar 1 obrigatório faltante → concluir e encerrar a coleta.
- **RF-11** Regra do Leo (28/12): qualificou e enviou o e-mail ao comercial → lead em `qualificado`, sem follow-up, fora da responsabilidade do agente. Se o comercial responder ao e-mail com as informações, o agente retoma: gera a proposta, envia, move para `proposta_enviada` e faz o follow-up. **O código atual já se comporta assim** (`qualificado` não tem cadência; o pedido fica aberto para a resposta; `Proposal::SuccessHandler` move a etapa e inscreve na cadência): preservar e cobrir com teste de regressão. Única mudança: o rótulo "aguardando o Artur" vira "Entregue ao comercial" e não conta como pendência do agente. `handled_manually` só quando a proposta foi mesmo enviada por fora, porque fecha o pedido para respostas.

## Critérios de aceite (casos reais anonimizados)
1. 9 obrigatórios respondidos, sendo `area` inferida → conclui, cria 1 pedido de orçamento, 0 perguntas complementares.
2. E-mail informado só como "para envio" → conclui.
3. "Estou conversando com inteligência artificial?" duas vezes → 2 respostas transparentes, 0 textos de valores.
4. "Falar com atendente" duas vezes em `em_qualificacao` → 1ª tenta ajudar, 2ª encaminha.
5. "Quero um orçamento" na primeira mensagem → segue a coleta; no máximo 1 texto de valores na conversa inteira.
6. Resposta da IA com status `failed` → lead não conta como respondido.
7. Regressão: em `qualificado` com pedido enviado, a escada e-mail primeiro → link continua igual.
8. Tentativa de e-mail para o lead fora da proposta aprovada → bloqueada e auditada.
9. Replay das conversas reais anonimizadas de dezembro: 0 loops, 0 campos repetidos, todos os leads completos com pedido criado.
10. E-mail de qualificação enviado → 0 pendências do agente, 0 follow-ups; resposta posterior do comercial ainda gera a proposta para aprovação.

## Achados do protótipo (28/12) — considerar no PLAN
Referência validada em simulador com casos reais: `.spec/inputs/scansolo-correcao-loops-ref.patch` (base `adfaba99b0`; não passou pela suíte completa). Usar como referência, conferindo cada ponto contra o código; não aplicar às cegas.
- **RF-01:** não ampliar `SATISFIED_STATUSES`. Vários consumidores e `consumer_consistency_spec` dependem de `inferido` não satisfazer. Só a conclusão muda: conclui quando nenhum obrigatório está `faltante`.
- **RF-02:** `consumer_consistency_spec` proíbe a `QualificationFieldAction` de ler `lead_state.fields`/`['status']`; a checagem fica no `LeadState::Writer`. Espelhar no contato, porque a entrega da proposta usa `contact.email`. Um `email` na mesma chamada prevalece.
- **RF-03:** com `em_bloco`, o fallback só pergunta todos os pendentes no turno que inicia o bloco (senão o validador barra com `bulk_incomplete`); depois, só obrigatórios.
- **RF-04:** motivos de preço = `assunto_orcamento`, `negociacao`, `duvida_proposta` ou `negotiation_requested`. No turno que oferece a lista (`collection_offer_instructed`), manter a resposta do modelo, senão a oferta fica registrada sem ter sido enviada. Se o modelo anunciar o contato e ele for recusado, a frase não pode sair incompleta.
- **RF-04, risco:** com a resposta do modelo valendo mais vezes, "10% de desconto" passaria, porque `PRICE_PATTERN` só barra valor em reais. Incluir desconto percentual.
- **RF-05/RF-06:** contar o 1º pedido pelos eventos `commercial.escalation_refused`, ignorando perguntas sobre IA, mesmo que o modelo as marque como `pedido_humano`. Cuidado com "ia" verbo ("a obra ia começar"). Texto próprio para o pedido de pessoa aprovado, sem falar de valores.
- **RF-07:** cada texto fixo repetível precisa de uma variante.
- **RF-08:** relatórios semanais já salvos não têm a contagem nova; a tela precisa tolerar a ausência.
- **RF-09:** hoje o e-mail de correção vai para o remetente da resposta (`message.sender.email`); passar a usar o destinatário publicado.
- **Testes que mudam por decisão:** `completion_service`, `attempt_runner`, `escalacao_filtrada`, `escalacao_comercial_wame`, `email_thread`, `period_summary` e os de tela com "Aguardando o Artur".
- Sem migração.

## Fora de escopo
Templates Meta, cadências, Fatia 3 e Fatia 4b.

## Regras fixas
1 resposta externa por evento; nada de preço inventado; migrações só aditivas; não corrigir leads antigos automaticamente; sem commit, push ou deploy sem autorização; suíte completa `./scripts/ralph-test.sh` verde.
