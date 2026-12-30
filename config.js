// Configuração pública do Supabase. Preencha com os valores de: Project Settings → API.
// Pode ficar no código: a segurança vem das políticas RLS. NUNCA coloque a chave service_role aqui.
// Enquanto estiver vazio, o app funciona no modo local (dados só neste aparelho), como antes.
window.MORPHIX_CONFIG = {
  supabaseUrl: '',
  supabaseAnonKey: '',
  allowLocalMode: true   // mostra "Experimentar sem conta" na tela de login
};
