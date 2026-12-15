-- ============================================================================
-- FOCO-146 · Bloco 4 Progressao de Fase -> sincroniza avaliacoes_risco
-- ----------------------------------------------------------------------------
-- Quando o clinico preenche o Bloco 4 (risco_sustentabilidade) no formulario
-- de Progressao de Fase e indica risco Moderado ou Alto, esta trigger cria
-- automaticamente uma avaliacao formal em `avaliacoes_risco`.
--
-- Resultado:
--   - `cards_do_quadro.pode_avancar` fica false imediatamente
--   - O trigger `tg_pacientes_trava_avanco_fase` bloqueia o UPDATE em pacientes
--   - O frontend (banner vermelho + botao desabilitado) reflete o bloqueio
--
-- Resultado 'baixo' NAO sincroniza de volta — a remocao do bloqueio requer
-- preenchimento do formulario formal de Avaliacao de Risco pelo clinico.
-- ============================================================================

create or replace function focoh_interno.tg_respostas_bloco_risco_sincronizar()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  v_limiar_mod  int;
  v_limiar_alto int;
  v_escore      int;
begin
  -- Filtra: apenas progressao_fase / bloco risco_sustentabilidade / resultado graduado
  if new.formulario_tipo  <> 'progressao_fase'       then return new; end if;
  if new.bloco            <> 'risco_sustentabilidade' then return new; end if;
  if new.resultado not in ('moderado', 'alto')        then return new; end if;

  -- Le os limiares configurados
  select c.limiar_moderado, c.limiar_alto
    into v_limiar_mod, v_limiar_alto
    from public.config_protocolo_vermelho c
   where c.id = 1;

  -- Tabela ainda nao configurada: nao bloqueia (fail open)
  if v_limiar_mod is null then return new; end if;

  -- Escore minimo que mapeia para o nivel declarado (fica dentro de 1-20)
  v_escore := case new.resultado
    when 'alto'     then greatest(1, least(coalesce(v_limiar_alto, least(v_limiar_mod + 5, 20)), 20))
    when 'moderado' then greatest(1, least(v_limiar_mod, 20))
  end;

  -- Insere avaliacao formal. Os triggers existentes em avaliacoes_risco:
  --   avaliacoes_risco_10_derivar_nivel     -> deriva nivel a partir do escore
  --   avaliacoes_risco_20_desativar_anteriores -> desativa avaliacao anterior
  insert into public.avaliacoes_risco (
    paciente_id,
    escore,
    avaliado_por,
    avaliado_em,
    ativo
  ) values (
    new.paciente_id,
    v_escore,
    new.autor_user_id,
    coalesce(new.enviado_em, now()),
    true
  );

  return new;
end;
$$;

comment on function focoh_interno.tg_respostas_bloco_risco_sincronizar() is
  'FOCO-146: propaga resultado do Bloco 4 (risco_sustentabilidade) de respostas_formulario para avaliacoes_risco quando moderado/alto, garantindo que pode_avancar reflita o resultado imediatamente.';

-- Remove trigger anterior se existir (idempotencia)
drop trigger if exists respostas_bloco_risco_sincronizar on public.respostas_formulario;

create trigger respostas_bloco_risco_sincronizar
  after insert on public.respostas_formulario
  for each row
  execute function focoh_interno.tg_respostas_bloco_risco_sincronizar();

comment on trigger respostas_bloco_risco_sincronizar on public.respostas_formulario is
  'FOCO-146: dispara quando Bloco 4 e enviado com moderado/alto, criando avaliacao de risco formal.';
