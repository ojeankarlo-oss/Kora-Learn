import { createClient } from "npm:@supabase/supabase-js@2.52.0";
import { ativarConvite } from "../../../src/lib/ativarConvite.js";

// Pública (quem ativa ainda não tem sessão): a autorização é o convite institucional.
// A service_role fica só aqui: lê o convite e o cadastro e cria a identidade.
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

async function sha256Hex(texto: string): Promise<string> {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(texto));
  return Array.from(new Uint8Array(bytes), (b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ erro: "metodo nao permitido" }, 405);

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !serviceRoleKey) throw new Error("configuracao");
    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const entrada = await req.json().catch(() => null);
    const { status, corpo } = await ativarConvite(entrada, {
      agora: () => Date.now(),
      hash: sha256Hex,
      buscarConvite: async (hash: string) => {
        const { data, error } = await admin.from("usuario_vinculo_convites")
          .select("usuario_id, tenant_id, expires_at, consumed_at").eq("token_hash", hash).maybeSingle();
        if (error) throw new Error("consulta_convite");
        return data;
      },
      buscarUsuario: async (id: string) => {
        const { data, error } = await admin.from("usuarios")
          .select("tenant_id, email, perfil, ativo, auth_user_id").eq("id", id).maybeSingle();
        if (error) throw new Error("consulta_usuario");
        return data;
      },
      criarIdentidade: async (email: string, senha: string) => {
        const { error } = await admin.auth.admin.createUser({
          email, password: senha, email_confirm: false, app_metadata: { kora_convite: true },
        });
        if (!error) return "criada";
        if (error.code === "email_exists" || error.code === "user_already_exists") return "existente";
        if (error.code === "weak_password") return "senha_recusada";
        throw new Error("criar_identidade");
      },
      enviarConfirmacao: async (email: string) => {
        const { error } = await admin.auth.resend({ type: "signup", email });
        return !error;
      },
    });
    return json(corpo, status);
  } catch (e) {
    // Só o nome da etapa: nunca e-mail, senha, convite ou erro bruto.
    const etapa = e instanceof Error && /^[a-z_]{1,40}$/.test(e.message) ? e.message : "inesperado";
    console.error(JSON.stringify({ service: "ativar-convite", etapa }));
    return json({ erro: "ativacao indisponivel" }, 500);
  }
});
