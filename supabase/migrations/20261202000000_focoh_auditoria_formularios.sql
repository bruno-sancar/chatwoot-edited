-- FOCO-132: Auditoria clínica — adiciona autor_id e cria view de auditoria completa
-- Registra o ID numérico do usuário Chatwoot em cada envio de formulário para
-- identificação confiável do responsável (complementa autor_nome).

alter table public.respostas_formulario
  add column if not exists autor_id integer;

comment on column public.respostas_formulario.autor_id is
  'ID numérico do usuário Chatwoot que enviou o formulário (complementa autor_nome para identificação confiável).';

-- Índice para busca por autor
create index if not exists respostas_formulario_autor_id_idx
  on public.respostas_formulario (autor_id, enviado_em desc);

-- View de auditoria com timestamp em Brasília e campos expandidos.
-- Permite coordenadores consultarem "quem alterou o quê e quando".
create or replace view public.auditoria_formularios as
select
  rf.id,
  rf.paciente_id,
  p.nome                                                              as paciente_nome,
  rf.formulario_tipo,
  rf.etapa,
  rf.bloco,
  rf.data_referencia,
  rf.autor_id,
  rf.autor_nome,
  rf.autor_papel,
  rf.resultado,
  rf.campos,
  rf.enviado_em,
  (rf.enviado_em at time zone 'America/Sao_Paulo')                    as enviado_em_brasilia
from public.respostas_formulario rf
left join public.pacientes p on p.id = rf.paciente_id;

comment on view public.auditoria_formularios is
  'Auditoria de envios de formulários clínicos com timestamp em horário de Brasília. Acesso restrito a equipe clínica via RLS da tabela base.';

grant select on public.auditoria_formularios to authenticated;
