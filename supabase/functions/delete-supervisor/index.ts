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
    if (!authHeader) {
      return json({ error: "Not signed in." }, 401);
    }

    const body = (await req.json()) as Body;
    const membershipId = body.membership_id?.trim() ?? "";
    if (!UUID_RE.test(membershipId)) {
      return json({ error: "Invalid membership id." }, 400);
    }

    const userClient = createClient(supabaseUrl, anonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
      global: { headers: { Authorization: authHeader } },
    });

    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    const {
      data: { user: caller },
      error: userError,
    } = await admin.auth.getUser(jwt);
    if (userError || !caller) {
      return json({ error: "Invalid session." }, 401);
    }

    const { data: membership, error: membershipLookupError } = await admin
      .from("organization_memberships")
      .select("id, user_id, organization_id, role")
      .eq("id", membershipId)
      .maybeSingle();

    if (membershipLookupError) {
      return json({ error: membershipLookupError.message }, 400);
    }
    if (!membership) {
      return json({ error: "Supervisor not found." }, 404);
    }
    if (membership.role !== "supervisor") {
      return json({ error: "Not a supervisor membership." }, 400);
    }

    const targetUserId = membership.user_id;

    const { error: rpcError } = await userClient.rpc("admin_delete_supervisor", {
      p_membership_id: membershipId,
    });
    if (rpcError) {
      return json({ error: rpcError.message }, 400);
    }

    const { data: platformAdmin } = await admin
      .from("platform_admins")
      .select("user_id")
      .eq("user_id", targetUserId)
      .maybeSingle();

    const { count: membershipCount, error: countError } = await admin
      .from("organization_memberships")
      .select("*", { count: "exact", head: true })
      .eq("user_id", targetUserId);

    if (countError) {
      return json({ error: countError.message }, 400);
    }

    if (platformAdmin || (membershipCount ?? 0) > 0) {
      return json({ ok: true, auth_removed: false });
    }

    const { error: deleteError } = await admin.auth.admin.deleteUser(targetUserId);
    if (!deleteError) {
      return json({ ok: true, auth_removed: true });
    }

    const { error: banError } = await admin.auth.admin.updateUserById(targetUserId, {
      ban_duration: "876000h",
    });
    if (banError) {
      console.warn("delete-supervisor: ban failed:", banError.message);
    }

    await admin
      .from("user_profiles")
      .update({ is_active: false })
      .eq("id", targetUserId);

    return json({
      ok: true,
      auth_removed: false,
      login_disabled: true,
    });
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