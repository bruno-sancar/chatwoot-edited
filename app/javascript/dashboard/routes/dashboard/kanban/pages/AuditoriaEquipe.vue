<script setup>
import { ref, computed, onMounted, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { useStore } from 'vuex';
import Spinner from 'dashboard/components-next/spinner/Spinner.vue';
import { getFocohSupabaseClient, obterFocohToken } from '../focohSupabaseClient';

const route = useRoute();
const router = useRouter();
const store = useStore();

// ---- Estado ----
const isLoadingInit = ref(true);
const isLoading = ref(false);
const erro = ref(null);
const papeisAtuais = ref([]);

// Mês de referência (YYYY-MM)
const hoje = new Date();
const mesAtual = ref(
  `${hoje.getFullYear()}-${String(hoje.getMonth() + 1).padStart(2, '0')}`
);

// Lista de profissionais do mês
const profissionais = ref([]);
const profissionalSelecionado = ref(null); // { autor_id, autor_nome }

// Registros com campos expandidos visíveis
const camposExpandidos = ref(new Set());

// Registros do profissional selecionado
const registros = ref([]);

const ehCoordenador = computed(() =>
  papeisAtuais.value.some(r => ['coordenacao_tecnica', 'diretor_geral'].includes(r))
);

// Registros agrupados por paciente_id
const registrosPorPaciente = computed(() => {
  const grupos = new Map();
  for (const r of registros.value) {
    if (!grupos.has(r.paciente_id)) grupos.set(r.paciente_id, []);
    grupos.get(r.paciente_id).push(r);
  }
  return [...grupos.entries()].map(([pacienteId, regs]) => ({
    pacienteId,
    pacienteNome: regs[0]?.paciente_nome ?? pacienteId,
    registros: regs,
  }));
});

const TIPO_LABEL = {
  admissao: 'Admissão e Triagem',
  progressao_fase: 'Progressão de Fase',
  avaliacao_risco: 'Avaliação de Risco',
  evolucao_semanal: 'Laudo Semanal',
  ficha_admissao: 'Ficha de Admissão',
};

const BLOCO_LABEL = {
  clinico: 'Clínico',
  terapeutico: 'Terapêutico',
  disciplinar: 'Disciplinar',
  risco: 'Risco',
  rede_apoio: 'Rede de Apoio',
};

// ---- Intervalo do mês ----
function intervaloDeMes(mes) {
  const [ano, m] = mes.split('-').map(Number);
  const inicio = new Date(ano, m - 1, 1);
  const fim = new Date(ano, m, 0); // último dia do mês
  const pad = n => String(n).padStart(2, '0');
  return {
    inicio: `${ano}-${pad(m)}-01T00:00:00`,
    fim: `${fim.getFullYear()}-${pad(fim.getMonth() + 1)}-${pad(fim.getDate())}T23:59:59`,
  };
}

function decodeJwtPayload(token) {
  try {
    const b64 = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    return JSON.parse(atob(b64));
  } catch {
    return null;
  }
}

// ---- Carrega lista de profissionais do mês ----
const carregarProfissionais = async () => {
  const supabase = getFocohSupabaseClient();
  if (!supabase) return;

  const { inicio, fim } = intervaloDeMes(mesAtual.value);

  const { data, error } = await supabase
    .from('respostas_formulario')
    .select('autor_nome, autor_papel, autor_id')
    .gte('enviado_em', inicio)
    .lte('enviado_em', fim)
    .not('autor_nome', 'is', null);

  if (error) return;

  // Deduplicar por autor_id quando disponível, senão por autor_nome
  const unique = new Map();
  for (const r of data ?? []) {
    const chave = r.autor_id != null ? `id:${r.autor_id}` : `nome:${r.autor_nome}`;
    if (r.autor_nome && !unique.has(chave)) unique.set(chave, r);
  }
  profissionais.value = [...unique.values()].sort((a, b) =>
    a.autor_nome.localeCompare(b.autor_nome, 'pt-BR')
  );
};

// ---- Formatar timestamp em horário de Brasília ----
const formatarBrasilia = iso => {
  if (!iso) return '—';
  try {
    return new Intl.DateTimeFormat('pt-BR', {
      timeZone: 'America/Sao_Paulo',
      day: '2-digit', month: 'short', year: 'numeric',
      hour: '2-digit', minute: '2-digit',
    }).format(new Date(iso));
  } catch {
    return iso;
  }
};

// ---- Carrega registros do profissional selecionado ----
const carregarRegistros = async () => {
  if (!profissionalSelecionado.value) {
    registros.value = [];
    return;
  }

  const supabase = getFocohSupabaseClient();
  if (!supabase) return;

  isLoading.value = true;
  erro.value = null;

  const { inicio, fim } = intervaloDeMes(mesAtual.value);

  try {
    await obterFocohToken();
    let query = supabase
      .from('respostas_formulario')
      .select(`
        id,
        paciente_id,
        formulario_tipo,
        bloco,
        etapa,
        data_referencia,
        enviado_em,
        resultado,
        campos,
        autor_nome,
        autor_papel,
        autor_id,
        pacientes ( nome )
      `)
      .gte('enviado_em', inicio)
      .lte('enviado_em', fim)
      .order('enviado_em', { ascending: false });

    // Filtrar por autor_id quando disponível (mais confiável), senão por nome
    const prof = profissionalSelecionado.value;
    if (prof.autor_id != null) {
      query = query.eq('autor_id', prof.autor_id);
    } else {
      query = query.eq('autor_nome', prof.autor_nome);
    }

    const { data, error } = await query;

    if (error) throw error;

    registros.value = (data ?? []).map(r => ({
      ...r,
      paciente_nome: r.pacientes?.nome ?? r.paciente_id,
    }));
  } catch (e) {
    erro.value = e.message ?? 'Erro ao carregar registros.';
  } finally {
    isLoading.value = false;
  }
};

// ---- Watchers ----
watch(mesAtual, async () => {
  profissionalSelecionado.value = null;
  registros.value = [];
  await carregarProfissionais();
});

watch(profissionalSelecionado, () => carregarRegistros());

// ---- Mount ----
onMounted(async () => {
  const supabase = getFocohSupabaseClient();
  if (supabase) {
    const token = await obterFocohToken();
    const payload = decodeJwtPayload(token);
    const roles =
      payload?.app_metadata?.roles ??
      (payload?.app_metadata?.role ? [payload.app_metadata.role] : []);
    papeisAtuais.value = roles;
  }

  if (!ehCoordenador.value) {
    // Redireciona quem não é coordenador
    router.replace({
      name: 'kanban_clinico_atividades',
      params: route.params,
    });
    return;
  }

  await carregarProfissionais();
  isLoadingInit.value = false;
});

const voltarAtividades = () =>
  router.push({ name: 'kanban_clinico_atividades', params: route.params });

// Abre o histórico do paciente em nova tab de navegação
const abrirHistorico = pacienteId =>
  router.push({
    name: 'kanban_clinico_historico_paciente',
    params: { ...route.params, pacienteId },
  });

const corResultado = resultado => {
  if (resultado === 'apto' || resultado === 'baixo') return 'bg-n-teal-3 text-n-teal-11';
  if (resultado === 'nao_apto' || resultado === 'alto') return 'bg-n-ruby-3 text-n-ruby-11';
  if (resultado === 'moderado') return 'bg-n-amber-3 text-n-amber-11';
  return 'bg-n-slate-3 text-n-slate-11';
};

// Nomes dos meses em PT-BR para o seletor
const MESES = [
  'Janeiro', 'Fevereiro', 'Março', 'Abril', 'Maio', 'Junho',
  'Julho', 'Agosto', 'Setembro', 'Outubro', 'Novembro', 'Dezembro',
];

function mesesDisponiveis() {
  const opcoes = [];
  const agora = new Date();
  for (let i = 0; i < 6; i++) {
    const d = new Date(agora.getFullYear(), agora.getMonth() - i, 1);
    const val = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
    opcoes.push({ value: val, label: `${MESES[d.getMonth()]} ${d.getFullYear()}` });
  }
  return opcoes;
}
</script>

<template>
  <section class="flex flex-col w-full h-full overflow-hidden bg-n-surface-1">
    <!-- Header -->
    <header class="px-6 py-5 border-b border-n-weak shrink-0">
      <button
        type="button"
        class="flex items-center gap-1.5 text-label-small text-n-slate-10 hover:text-n-slate-12 transition-colors mb-3"
        @click="voltarAtividades"
      >
        <span class="i-lucide-arrow-left w-3.5 h-3.5" />
        Atividades da equipe
      </button>
      <h1 class="text-heading-1 text-n-slate-12">Auditoria por profissional</h1>
      <p class="mt-1 text-body-sm text-n-slate-11">
        Registros lançados por cada membro da equipe no mês selecionado.
      </p>
    </header>

    <!-- Loading inicial (verificando permissão) -->
    <div v-if="isLoadingInit" class="flex items-center justify-center flex-1">
      <Spinner :size="28" />
    </div>

    <template v-else>
      <!-- Filtros -->
      <div class="px-6 py-4 border-b border-n-weak flex flex-wrap gap-4 items-end">
        <!-- Mês -->
        <div class="flex flex-col gap-1">
          <label class="text-label-small text-n-slate-10 font-medium">Mês de referência</label>
          <select
            v-model="mesAtual"
            class="text-body-sm text-n-slate-12 bg-n-solid-1 border border-n-weak rounded-lg px-3 py-2 focus:outline-none focus:ring-2 focus:ring-n-brand"
          >
            <option v-for="op in mesesDisponiveis()" :key="op.value" :value="op.value">
              {{ op.label }}
            </option>
          </select>
        </div>

        <!-- Profissional -->
        <div class="flex flex-col gap-1 min-w-48">
          <label class="text-label-small text-n-slate-10 font-medium">Profissional</label>
          <select
            v-model="profissionalSelecionado"
            class="text-body-sm text-n-slate-12 bg-n-solid-1 border border-n-weak rounded-lg px-3 py-2 focus:outline-none focus:ring-2 focus:ring-n-brand"
          >
            <option :value="null">— Selecione —</option>
            <option
              v-for="p in profissionais"
              :key="p.autor_id ?? p.autor_nome"
              :value="p"
            >
              {{ p.autor_nome }}
              <template v-if="p.autor_papel"> ({{ p.autor_papel }})</template>
            </option>
          </select>
        </div>

        <!-- Nenhum profissional registrado no mês -->
        <p
          v-if="!profissionais.length"
          class="text-body-sm text-n-slate-10 self-end pb-2"
        >
          Nenhum registro encontrado para este mês.
        </p>
      </div>

      <!-- Body -->
      <div class="flex-1 overflow-y-auto p-6">

        <!-- Nenhum profissional selecionado -->
        <div v-if="!profissionalSelecionado" class="flex flex-col items-center justify-center py-20 gap-3 text-n-slate-10">
          <span class="i-lucide-search w-10 h-10 text-n-slate-8" />
          <p class="text-body-main">Selecione um profissional para ver os registros.</p>
        </div>

        <!-- Loading dos registros -->
        <div v-else-if="isLoading" class="flex items-center justify-center py-20">
          <Spinner :size="28" />
        </div>

        <!-- Erro -->
        <div v-else-if="erro" class="p-4 rounded-xl bg-n-ruby-2 border border-n-ruby-6 text-body-main text-n-ruby-11">
          {{ erro }}
        </div>

        <!-- Sem registros -->
        <div v-else-if="!registros.length" class="flex flex-col items-center justify-center py-20 gap-3 text-n-slate-10">
          <span class="i-lucide-file-x w-10 h-10 text-n-slate-8" />
          <p class="text-body-main">Nenhum registro de <strong class="text-n-slate-12">{{ profissionalSelecionado?.autor_nome }}</strong> neste mês.</p>
        </div>

        <!-- Registros agrupados por paciente -->
        <template v-else>
          <p class="text-label-small text-n-slate-10 mb-4">
            {{ registros.length }} registro{{ registros.length > 1 ? 's' : '' }} em
            {{ registrosPorPaciente.length }} paciente{{ registrosPorPaciente.length > 1 ? 's' : '' }}
          </p>

          <div class="flex flex-col gap-4">
            <div
              v-for="grupo in registrosPorPaciente"
              :key="grupo.pacienteId"
              class="border border-n-weak rounded-xl bg-n-solid-1 overflow-hidden"
            >
              <!-- Cabeçalho do paciente -->
              <div class="flex items-center justify-between gap-3 px-4 py-3 border-b border-n-weak bg-n-surface-2">
                <span class="text-heading-3 text-n-slate-12">{{ grupo.pacienteNome }}</span>
                <button
                  type="button"
                  class="text-label-small text-n-slate-10 hover:text-n-brand transition-colors flex items-center gap-1"
                  @click="abrirHistorico(grupo.pacienteId)"
                >
                  <span class="i-lucide-external-link w-3.5 h-3.5" />
                  Histórico
                </button>
              </div>

              <!-- Registros do paciente -->
              <ol class="divide-y divide-n-weak">
                <li
                  v-for="reg in grupo.registros"
                  :key="reg.id"
                  class="px-4 py-3 flex flex-col gap-2"
                >
                  <div class="flex items-start justify-between gap-3">
                    <div class="flex flex-col gap-0.5 min-w-0">
                      <div class="flex items-center gap-2 flex-wrap">
                        <span class="text-body-sm font-medium text-n-slate-12">
                          {{ TIPO_LABEL[reg.formulario_tipo] ?? reg.formulario_tipo }}
                          <template v-if="reg.bloco"> · {{ BLOCO_LABEL[reg.bloco] ?? reg.bloco }}</template>
                        </span>
                        <span
                          v-if="reg.resultado"
                          class="rounded-full px-2 py-0.5 text-label-small"
                          :class="corResultado(reg.resultado)"
                        >
                          {{ reg.resultado }}
                        </span>
                      </div>
                      <span class="text-label-small text-n-slate-10">
                        {{ formatarBrasilia(reg.enviado_em) }} · Ref.: {{ reg.data_referencia ?? '—' }}
                      </span>
                    </div>
                    <button
                      v-if="reg.campos?.length"
                      type="button"
                      class="text-label-small text-n-slate-10 hover:text-n-brand transition-colors shrink-0 flex items-center gap-1"
                      @click="camposExpandidos.has(reg.id) ? camposExpandidos.delete(reg.id) : camposExpandidos.add(reg.id)"
                    >
                      <span :class="camposExpandidos.has(reg.id) ? 'i-lucide-chevron-up' : 'i-lucide-chevron-down'" class="w-3.5 h-3.5" />
                      {{ reg.campos.length }} campos
                    </button>
                  </div>
                  <!-- Campos expandidos -->
                  <div v-if="camposExpandidos.has(reg.id)" class="rounded-lg bg-n-surface-2 border border-n-weak p-3 flex flex-col gap-1.5">
                    <div
                      v-for="campo in reg.campos.filter(c => !c.sigiloso)"
                      :key="campo.campo_chave"
                      class="flex gap-2 text-label-small"
                    >
                      <span class="text-n-slate-10 shrink-0 w-40 truncate" :title="campo.rotulo">{{ campo.rotulo }}</span>
                      <span class="text-n-slate-12 font-medium flex-1">
                        {{ campo.valor ?? '—' }}
                      </span>
                    </div>
                    <p v-if="reg.campos.some(c => c.sigiloso)" class="text-label-small text-n-slate-10 italic mt-1">
                      Campos sigilosos omitidos.
                    </p>
                  </div>
                </li>
              </ol>
            </div>
          </div>
        </template>

      </div>
    </template>
  </section>
</template>
