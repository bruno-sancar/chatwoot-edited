-- FOCO-124: Marcar campos como sigilosos para exclusão do envio semanal às famílias
-- Data: 2026-11-30
--
-- Campos com sigiloso=true não são incluídos nos envios automáticos à rede de apoio.
-- A Rede Focoh definirá quais campos são sigilosos via painel de Configurações.

ALTER TABLE definicoes_formulario
  ADD COLUMN IF NOT EXISTS sigiloso boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN definicoes_formulario.sigiloso IS
  'Quando verdadeiro, o campo é omitido nos envios automáticos de laudo semanal à rede de apoio/famílias (FOCO-124).';
