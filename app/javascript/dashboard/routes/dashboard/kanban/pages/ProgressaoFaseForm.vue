<script setup>
import { ref, computed, onMounted } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { useStore } from 'vuex';
import { useI18n } from 'vue-i18n';
import { useAlert } from 'dashboard/composables';

import Spinner from 'dashboard/components-next/spinner/Spinner.vue';
import Button from 'dashboard/components-next/button/Button.vue';
import FocohBlocoFormulario from '../components/FocohBlocoFormulario.vue';
import FocohNavegacaoPaciente from '../components/FocohNavegacaoPaciente.vue';
import { useFocohFormularios } from '../composables/useFocohFormularios';
import { useFocohKanban } from '../useFocohKanban';
import { getFocohSupabaseClient, obterFocohToken } from '../focohSupabaseClient';

const { t } = useI18n();
const store = useStore();
const currentUserName = () => store.getters['auth/getCurrentUser']?.name ?? '';
const currentUserId = () => store.getters['auth/getCurrentUser']?.id ?? null;
const route = useRoute();
const router = useRouter();
const pacienteId = route.params.pacienteId;

const TRANSICAO_POR_FASE = {
  admissao_triagem:  'admissao_f1',
  fase1_autocritica: 'f1_f2',
  fase2_disciplina:  'f2_f3',
  fase3_empatia:     'f3_f4',
  fase4_identidade:  'f4_alta',
};

// FOCO-133: label legível para o cabeçalho
const TRANSICAO_LABEL = {
  admissao_f1: 'Admissão → Fase 1',
  f1_f2:       'Fase 1 → Fase 2',
  f2_f3:       'Fase 2 → Fase 3',
  f3_f4:       'Fase 3 → Fase 4',
  f4_alta:     'Fase 4 → Alta',
};

const BLOCO_ORDEM = ['clinico', 'terapeutico', 'disciplinar', 'risco_sustentabilidade', 'rede_apoio_continuidade'];

const BLOCO_TITULO = {
  clinico: 'FOCOH_KANBAN.PROGRESSAO.BLOCO_CLINICO',
  terapeutico: 'FOCOH_KANBAN.PROGRESSAO.BLOCO_TERAPEUTICO',
  disciplinar: 'FOCOH_KANBAN.PROGRESSAO.BLOCO_DISCIPLINAR',
  risco_sustentabilidade: 'FOCOH_KANBAN.PROGRESSAO.BLOCO_RISCO',
  rede_apoio_continuidade: 'FOCOH_KANBAN.PROGRESSAO.BLOCO_REDE_APOIO',
};

const BLOCOS_COM_DECISAO = new Set(['clinico', 'terapeutico', 'disciplinar']);

// FOCO-146: Bloco 4 avalia nível de risco (baixo/moderado/alto)
const BLOCOS_COM_DECISAO_RISCO = new Set(['risco_sustentabilidade']);
const OPCOES_DECISAO_RISCO = [
  { value: 'baixo', label: 'Risco Baixo' },
  { value: 'moderado', label: 'Risco Moderado' },
  { value: 'alto', label: 'Risco Alto' },
];

const PROXIMA_FASE = {
  admissao_triagem:  'fase1_autocritica',
  fase1_autocritica: 'fase2_disciplina',
  fase2_disciplina:  'fase3_empatia',
  fase3_empatia:     'fase4_identidade',
  fase4_identidade:  'alta_hospitalar',
};

const LAUDO_LABEL = {
  clinico:     'Clínico',
  terapeutico: 'Terapêutico',
  disciplinar: 'Disciplinar',
};

const TEAM_MEDICOS = 9;
const TEAM_PSICOLOGOS = 12;

const { moverPaciente } = useFocohKanban();

const medicos = computed(() => store.getters['teamMembers/getTeamMembers'](TEAM_MEDICOS));
const psicologos = computed(() => store.getters['teamMembers/getTeamMembers'](TEAM_PSICOLOGOS));

const medicoNome = computed(() => {
  const id = paciente.value?.medico_responsavel_chatwoot_id;
  return id ? (medicos.value.find(m => m.id === id)?.name ?? null) : null;
});

const psicologoNome = computed(() => {
  const id = paciente.value?.psicologo_gerente_caso_chatwoot_id;
  return id ? (psicologos.value.find(p => p.id === id)?.name ?? null) : null;
});

// FOCO-129: avaliador esperado por bloco
const responsavelBloco = computed(() => ({
  clinico:     medicoNome.value,
  terapeutico: psicologoNome.value,
  disciplinar: null,
  risco_sustentabilidade:   psicologoNome.value,
  rede_apoio_continuidade:  psicologoNome.value,
}));

const paciente = ref(null);
const isLoadingPaciente = ref(true);
const erroPaciente = ref(null);
const blocoEnviadoNestaVisita = ref(new Set());
const resultadoBlocoRisco = ref(null); // FOCO-146: null | 'baixo' | 'moderado' | 'alto'
const cardData = ref(null);
const isAvancando = ref(false);

const {
  definicoes,
  isLoadingDefinicoes,
  carregarDefinicoes,
  definicoesPorBloco,
  isSubmitting,
  enviarResposta,
  historico,
  carregarHistorico,
} = useFocohFormularios();

const transicao = computed(() => TRANSICAO_POR_FASE[paciente.value?.fase] ?? null);
const podeAvancar = computed(() => cardData.value?.pode_avancar ?? false);
const laudosPendentes = computed(() => cardData.value?.laudos_pendentes ?? []);

// FOCO-146: bloqueia avanço quando Bloco 4 indica risco moderado ou alto
const blocoRiscoBloqueado = computed(() =>
  resultadoBlocoRisco.value === 'moderado' || resultadoBlocoRisco.value === 'alto'
);

const blocos = computed(() => {
  const ordemMap = Object.fromEntries(BLOCO_ORDEM.map((b, i) => [b, i]));
  const grupos = new Map();
  [...definicoes.value]
    .sort((a, b) => (ordemMap[a.bloco] ?? 99) - (ordemMap[b.bloco] ?? 99))
    .forEach(def => {
      const chave = def.bloco ?? '__geral__';
      if (!grupos.has(chave)) grupos.set(chave, []);
      grupos.get(chave).push(def);
    });
  return Array.from(grupos.entries())
    .filter(([bloco]) => bloco !== '__geral__')
    .map(([bloco, defs]) => ({ bloco, defs }));
});

const ultimoEnvioPorBloco = computed(() => {
  const mapa = {};
  historico.value
    .filter(r => r.formulario_tipo === 'progressao_fase' && r.etapa === transicao.value)
    .forEach(r => {
      if (!mapa[r.bloco]) mapa[r.bloco] = r;
    });
  return mapa;
});

// FOCO-131: todos os blocos desta transição foram enviados pelo menos uma vez
const todosOsBlocosEnviados = computed(() =>
  blocos.value.length > 0 &&
  blocos.value.every(({ bloco }) => !!ultimoEnvioPorBloco.value[bloco])
);

const carregarCardData = async () => {
  const supabase = getFocohSupabaseClient();
  if (!supabase) return;
  try {
    const { data, error } = await supabase.rpc('cards_do_quadro');
    if (!error) cardData.value = (data ?? []).find(c => c.id === pacienteId) ?? null;
  } catch (_) { /* silencioso — não impede o formulário */ }
};

const carregarPaciente = async () => {
  const supabase = getFocohSupabaseClient();
  if (!supabase) return;

  isLoadingPaciente.value = true;
  erroPaciente.value = null;

  try {
    await obterFocohToken();
    const { data, error } = await supabase
      .from('pacientes')
      .select('id, nome, fase, programa, medico_responsavel_chatwoot_id, psicologo_gerente_caso_chatwoot_id')
      .eq('id', pacienteId)
      .single();

    if (error) throw error;
    paciente.value = data;
  } catch (error) {
    erroPaciente.value = error;
  } finally {
    isLoadingPaciente.value = false;
  }
};

const onEnviarBloco = async (bloco, { respostas, resultado }) => {
  const { ok, error } = await enviarResposta({
    pacienteId,
    formularioTipo: 'progressao_fase',
    etapa: transicao.value,
    bloco,
    dataReferencia: new Date().toISOString().slice(0, 10),
    respostas,
    resultado,
    autorNome: currentUserName(),
    autorId: currentUserId(),
  });

  if (ok) {
    useAlert(t('FOCOH_KANBAN.PROGRESSAO.ENVIADO'));
    blocoEnviadoNestaVisita.value = new Set([...blocoEnviadoNestaVisita.value, bloco]);
    if (bloco === 'risco_sustentabilidade') resultadoBlocoRisco.value = resultado; // FOCO-146
    await carregarHistorico(pacienteId);
    await carregarCardData();

    // FOCO-131 + FOCO-146: auto-avanço bloqueado se risco moderado/alto no Bloco 4
    if (todosOsBlocosEnviados.value && podeAvancar.value && !blocoRiscoBloqueado.value) {
      await onAvancarFase();
    }
  } else {
    useAlert(error?.message ?? t('FOCOH_KANBAN.BLOCO.ENVIAR'));
  }
};

const onAvancarFase = async () => {
  if (!podeAvancar.value || blocoRiscoBloqueado.value) return; // FOCO-146
  const faseDestino = PROXIMA_FASE[paciente.value?.fase];
  if (!faseDestino) return;

  isAvancando.value = true;
  const { ok, error } = await moverPaciente(pacienteId, faseDestino);
  isAvancando.value = false;

  if (ok) {
    router.push({ name: 'kanban_clinico', params: { accountId: route.params.accountId } });
  } else {
    useAlert(error?.message ?? 'Avanço bloqueado. Verifique as pendências com a equipe.');
  }
};

onMounted(async () => {
  await carregarPaciente();
  if (transicao.value) {
    await carregarDefinicoes('progressao_fase', {
      programa: paciente.value.programa,
      etapa: transicao.value,
    });
  }
  await Promise.all([carregarHistorico(pacienteId), carregarCardData()]);
  store.dispatch('teamMembers/get', { teamId: TEAM_MEDICOS });
  store.dispatch('teamMembers/get', { teamId: TEAM_PSICOLOGOS });
});
</script>

<template>
  <section class="flex flex-col w-full h-full bg-n-surface-1">
    <div class="flex-1 overflow-y-auto p-6 flex flex-col gap-6">
      <div v-if="isLoadingPaciente" class="flex items-center justify-center flex-1">
        <Spinner :size="24" />
      </div>

      <template v-else-if="paciente">
        <header class="flex items-start gap-4">
          <div>
            <h1 class="text-heading-1 text-n-slate-12">
              {{ t('FOCOH_KANBAN.PROGRESSAO.TITULO') }}
            </h1>
            <p class="mt-1 text-body-main text-n-slate-11">
              {{ paciente.nome }}<template v-if="transicao"> · {{ TRANSICAO_LABEL[transicao] ?? transicao }}</template>
            </p>
          </div>
        </header>

        <div
          v-if="!transicao"
          class="flex flex-col items-center justify-center flex-1 gap-4 py-16 text-center"
        >
          <div class="w-12 h-12 rounded-full bg-n-teal-3 flex items-center justify-center">
            <span class="i-lucide-check-circle text-2xl text-n-teal-11" />
          </div>
          <div class="flex flex-col gap-1">
            <p class="text-heading-3 text-n-slate-12">
              {{ t('FOCOH_KANBAN.PROGRESSAO.SEM_TRANSICAO') }}
            </p>
            <p class="text-body-sm text-n-slate-11 max-w-xs">
              Este paciente concluiu todas as etapas do programa.
            </p>
          </div>
        </div>

        <div v-else-if="isLoadingDefinicoes" class="flex items-center justify-center flex-1">
          <Spinner :size="24" />
        </div>

        <div v-else class="flex flex-col gap-4">
          <div v-for="{ bloco, defs } in blocos" :key="bloco" class="flex flex-col gap-1">
            <FocohBlocoFormulario
              :titulo="t(BLOCO_TITULO[bloco] ?? bloco)"
              :definicoes="defs"
              :com-decisao="BLOCOS_COM_DECISAO.has(bloco) || BLOCOS_COM_DECISAO_RISCO.has(bloco)"
              :opcoes-decisao="BLOCOS_COM_DECISAO_RISCO.has(bloco) ? OPCOES_DECISAO_RISCO : undefined"
              :is-submitting="isSubmitting"
              :ultimo-envio="ultimoEnvioPorBloco[bloco]"
              :enviado="blocoEnviadoNestaVisita.has(bloco) || !!ultimoEnvioPorBloco[bloco]"
              @enviar="payload => onEnviarBloco(bloco, payload)"
            />
            <!-- FOCO-129: avaliador esperado por bloco -->
            <p
              v-if="responsavelBloco[bloco]"
              class="px-1 text-label-small text-n-slate-10 flex items-center gap-1"
            >
              <span class="i-lucide-user-check size-3" />
              {{ responsavelBloco[bloco] }}
            </p>
          </div>

          <!-- FOCO-115 + FOCO-131: Área de avanço de fase -->
          <div class="border-t border-n-weak pt-5 mt-1 flex flex-col gap-3">

            <!-- FOCO-131: Banner "todos enviados, avançando..." durante avanço automático -->
            <div
              v-if="isAvancando"
              class="flex items-center gap-3 rounded-xl p-4 bg-n-teal-2 border border-n-teal-6"
            >
              <Spinner :size="16" />
              <p class="text-body-sm font-medium text-n-teal-11">
                Todos os blocos enviados — avançando para a próxima fase…
              </p>
            </div>

            <!-- FOCO-131: Banner "todos enviados, aguardando desbloqueio" -->
            <div
              v-else-if="todosOsBlocosEnviados && !podeAvancar"
              class="flex items-center gap-3 rounded-xl p-4 bg-n-teal-2 border border-n-teal-6"
            >
              <span class="i-lucide-check-circle text-lg text-n-teal-11 shrink-0" />
              <p class="text-body-sm font-medium text-n-teal-11">
                Todos os blocos foram enviados.
              </p>
            </div>

            <!-- FOCO-146: Banner de bloqueio por risco Bloco 4 -->
            <div
              v-if="blocoRiscoBloqueado && !isAvancando"
              class="flex flex-col gap-1.5 rounded-xl p-4 bg-n-ruby-2 border border-n-ruby-6"
            >
              <p class="text-body-sm font-medium text-n-ruby-11">
                Avanço de fase bloqueado — Risco <span class="capitalize font-semibold">{{ resultadoBlocoRisco }}</span>
              </p>
              <p class="text-label-small text-n-ruby-10">
                O Bloco 4 indica risco acima de Baixo. É necessária uma nova Avaliação de Risco formal para liberar o avanço.
              </p>
            </div>

            <!-- FOCO-115: Banner de bloqueio de laudos pendentes -->
            <div
              v-if="!podeAvancar && !isAvancando && !blocoRiscoBloqueado"
              class="flex flex-col gap-1.5 rounded-xl p-4 bg-n-amber-2 border border-n-amber-6"
            >
              <p class="text-body-sm font-medium text-n-amber-11">
                Avanço de fase bloqueado
              </p>
              <p class="text-label-small text-n-amber-10">
                <template v-if="laudosPendentes.length > 0">
                  Laudos pendentes desta semana:
                  <span
                    v-for="tipo in laudosPendentes"
                    :key="tipo"
                    class="inline-flex items-center mx-0.5 px-1.5 py-0.5 rounded bg-n-amber-3 text-n-amber-11 text-label-small"
                  >{{ LAUDO_LABEL[tipo] ?? tipo }}</span>
                </template>
                <template v-else>
                  Risco ativo — avaliação de risco pendente ou nível acima de Baixo.
                </template>
              </p>
            </div>

            <!-- Botão manual (disponível enquanto não está avançando automaticamente) -->
            <Button
              v-if="!isAvancando"
              :label="'Avançar para próxima fase'"
              icon="i-lucide-arrow-right"
              :disabled="!podeAvancar || blocoRiscoBloqueado"
              @click="onAvancarFase"
            />
          </div>
        </div>
      </template>
    </div>
    <FocohNavegacaoPaciente />
  </section>
</template>
