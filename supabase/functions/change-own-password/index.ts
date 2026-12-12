import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

type Body = {
  current_password?: string;
  new_password?: string;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";

  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    if (!jwt) {
      return json({ error: "Not signed in." }, 401);
    }

    const body = (await req.json()) as Body;
    const currentPassword = body.current_password ?? "";
    const newPassword = body.new_password ?? "";

    if (!currentPassword) {
      return json({ error: "Enter your current password." }, 400);
    }
    if (newPassword.length < 8) {
      return json({ error: "Password must be at least 8 characters." }, 400);
    }
    if (currentPassword === newPassword) {
      return json({ error: "New password must be different from your current password." }, 400);
    }

    const {
      data: { user: caller },
      error: userError,
    } = await admin.auth.getUser(jwt);
    if (userError || !caller?.email) {
      return json({ error: "Invalid session." }, 401);
    }

    const verifyClient = createClient(supabaseUrl, anonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const { error: verifyError } = await verifyClient.auth.signInWithPassword({
      email: caller.email,
      password: currentPassword,
    });
    if (verifyError) {
      return json({ error: "Current password is incorrect." }, 400);
    }

    const { error: updateError } = await admin.auth.admin.updateUserById(caller.id, {
      password: newPassword,
    });
    if (updateError) {
      return json({ error: updateError.message }, 400);
    }

    let auditOrgId: string | null = null;
    let platformAudit = false;

    const { data: membership } = await admin
      .from("organization_memberships")
      .select("organization_id")
      .eq("user_id", caller.id)
      .eq("is_active", true)
      .order("created_at")
      .limit(1)
      .maybeSingle();

    if (membership?.organization_id) {
      auditOrgId = membership.organization_id;
    } else {
      const { data: platformAdmin } = await admin
        .from("platform_admins")
        .select("user_id")
        .eq("user_id", caller.id)
        .maybeSingle();
      if (platformAdmin) {
        const { data: org } = await admin
          .from("organizations")
          .select("id")
          .order("created_at")
          .limit(1)
          .maybeSingle();
        if (org?.id) {
          auditOrgId = org.id;
          platformAudit = true;
        }
      }
    }

    if (auditOrgId) {
      const { error: auditError } = await admin.from("audit_logs").insert({
        organization_id: auditOrgId,
        actor_id: caller.id,
        action: "change_own_password",
        entity_type: "user_profiles",
        entity_id: caller.id,
        after_data: platformAudit ? { platform_scope: true } : null,
      });
      if (auditError) {
        console.warn("audit_logs insert failed:", auditError.message);
      }
    }

    return json({ ok: true });
  } catch (err) {
    return json(
      { error: err instanceof Error ? err.message : "Request failed." },
      500,
    );
  }
});

function json(payload: unknown, status = 200) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}