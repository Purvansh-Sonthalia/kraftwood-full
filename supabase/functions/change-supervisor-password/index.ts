import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

type Body = {
  membership_id?: string;
  password?: string;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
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
    const membershipId = body.membership_id?.trim() ?? "";
    const password = body.password ?? "";

    if (!UUID_RE.test(membershipId)) {
      return json({ error: "Invalid supervisor." }, 400);
    }
    if (password.length < 8) {
      return json({ error: "Password must be at least 8 characters." }, 400);
    }

    const {
      data: { user: caller },
      error: userError,
    } = await admin.auth.getUser(jwt);
    if (userError || !caller) {
      return json({ error: "Invalid session." }, 401);
    }

    const { data: targetMembership, error: targetError } = await admin
      .from("organization_memberships")
      .select("id, user_id, organization_id, role, is_active")
      .eq("id", membershipId)
      .maybeSingle();

    if (targetError) {
      return json({ error: targetError.message }, 400);
    }
    if (!targetMembership?.is_active || targetMembership.role !== "supervisor") {
      return json({ error: "Supervisor not found." }, 404);
    }

    const { data: callerMembership, error: callerMembershipError } = await admin
      .from("organization_memberships")
      .select("id, role, is_active")
      .eq("organization_id", targetMembership.organization_id)
      .eq("user_id", caller.id)
      .maybeSingle();

    if (callerMembershipError) {
      return json({ error: callerMembershipError.message }, 400);
    }
    if (
      !callerMembership?.is_active ||
      !["owner", "admin"].includes(callerMembership.role)
    ) {
      return json({ error: "Only owners and admins can reset supervisor passwords." }, 403);
    }

    const { error: updateError } = await admin.auth.admin.updateUserById(
      targetMembership.user_id,
      { password, ban_duration: "none" },
    );
    if (updateError) {
      return json({ error: updateError.message }, 400);
    }

    const { data: profile } = await admin
      .from("user_profiles")
      .select("username")
      .eq("id", targetMembership.user_id)
      .maybeSingle();

    const { error: auditError } = await admin.from("audit_logs").insert({
      organization_id: targetMembership.organization_id,
      actor_id: caller.id,
      action: "change_supervisor_password",
      entity_type: "organization_memberships",
      entity_id: membershipId,
      after_data: {
        supervisor_user_id: targetMembership.user_id,
        username: profile?.username ?? null,
      },
    });
    if (auditError) {
      console.warn("audit_logs insert failed:", auditError.message);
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