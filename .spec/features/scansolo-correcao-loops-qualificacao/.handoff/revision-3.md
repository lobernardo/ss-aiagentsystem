# Revisão 3 do desenvolvedor (28/12/2026) — sem código, sem commit pelo agente

1. **Commits.** O Ralph faz 1 commit por fase.
   - Trocar "Sem commit, push ou deploy" (e variantes, ex.: SPEC "Commit, push ou deploy sem autorização") por: "o agente não faz commit, push nem deploy; o commit por fase é do Ralph".
   - Remover da T18 o critério "Nenhum commit novo no branch".
   - A checagem de migração passa a comparar com a base: `git diff --stat adfaba99b0 -- db/` vazio (SPEC RNF-01, PLAN, PHASES).

2. **T14 vai para a Phase 3, depois da T08**, nas duas visões (PLAN e PHASES). Motivo: `./scripts/ralph-test.sh` roda ao fim de cada fase, e a T08 muda o comportamento que `escalacao_filtrada_spec` e `escalacao_comercial_wame_spec` verificam.
   - Regra geral nas fases (registrar no PLAN e no cabeçalho do PHASES): teste existente que quebra por mudança prevista na SPEC é atualizado na mesma fase, sem remover cobertura. Conferir as demais fases com essa regra (ex.: specs de T09–T13 atualizados na Phase 2) e realocar o que for preciso.

3. **T08, PLACEHOLDER do contato prometido:**
   - A pergunta de identidade ("é uma IA?") devolve `:none`, sem auditoria, então `drop_promised_contact!` não roda. Se a resposta do modelo tiver o PLACEHOLDER nesse caso, trocar por `commercial.human_request.first`, em qualquer etapa.
   - Antes de `qualificado`, quando a resposta tiver PLACEHOLDER recusado, a troca é sempre por texto fixo completo, mesmo que a resposta contenha o e-mail e pergunte um campo.
   - Incluir teste dos dois casos.

4. **T06:** a regra de ordem em `CONTINUITY_RULES` não pode ser a última; `qualificacao_nao_informado_spec` exige que a última seja a de `nao_informado`. Atualizar as expectativas de tamanho e índice em `prompt_builder_spec`.
