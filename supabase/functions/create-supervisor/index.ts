import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const USERNAME_RE = /^[a-z0-9][a-z0-9._-]{2,31}$/;
const AUTH_EMAIL_DOMAIN = "login.kraftwood.internal";

type Body = {
  username?: string;
  password?: string;
  full_name?: string;
  organization_id?: string;
  worksite_id?: string | null;
  worksite_ids?: string[] | null;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  let createdUserId: string | null = null;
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
    const username = body.username?.trim().toLowerCase() ?? "";
    const password = body.password ?? "";
    const fullName = body.full_name?.trim() ?? "";
    const organizationId = body.organization_id?.trim() ?? "";
    const worksiteId = body.worksite_id?.trim() || null;
    const worksiteIdsRaw = Array.isArray(body.worksite_ids) ? body.worksite_ids : [];
    const worksiteIds = [
      ...new Set(
        worksiteIdsRaw
          .map((id) => (typeof id === "string" ? id.trim() : ""))
          .filter((id) => id.length > 0),
      ),
    ];
    if (worksiteId) {
      worksiteIds.unshift(worksiteId);
    }
    const uniqueWorksiteIds = [...new Set(worksiteIds)];

    if (!username || !password || !fullName || !organizationId) {
      return json(
        { error: "Username, password, full name, and organization are required." },
        400,
      );
    }
    if (!USERNAME_RE.test(username)) {
      return json({ error: "Invalid username." }, 400);
    }
    if (!UUID_RE.test(organizationId)) {
      return json({ error: "Invalid organization id." }, 400);
    }
    for (const wid of uniqueWorksiteIds) {
      if (!UUID_RE.test(wid)) {
        return json({ error: "Invalid worksite id." }, 400);
      }
    }
    if (password.length < 8) {
      return json({ error: "Password must be at least 8 characters." }, 400);
    }

    const email = `${username}@${AUTH_EMAIL_DOMAIN}`;

    const {
      data: { user },
      error: userError,
    } = await admin.auth.getUser(jwt);
    if (userError || !user) {
      return json({ error: "Invalid session." }, 401);
    }

    const { data: membership, error: membershipError } = await admin
      .from("organization_memberships")
      .select("id, role, is_active")
      .eq("organization_id", organizationId)
      .eq("user_id", user.id)
      .maybeSingle();

    if (membershipError) {
      return json({ error: membershipError.message }, 400);
    }
    if (!membership?.is_active || !["owner", "admin"].includes(membership.role)) {
      return json({ error: "Only owners and admins can create supervisors." }, 403);
    }

    for (const wid of uniqueWorksiteIds) {
      const { data: site, error: siteError } = await admin
        .from("worksites")
        .select("id")
        .eq("id", wid)
        .eq("organization_id", organizationId)
        .maybeSingle();
      if (siteError || !site) {
        return json({ error: "Worksite not found in this organization." }, 400);
      }
    }

    const { data: existingProfile } = await admin
      .from("user_profiles")
      .select("id")
      .eq("username", username)
      .maybeSingle();

    let supervisorUserId = existingProfile?.id ?? null;

    if (supervisorUserId) {
      const { data: existingInOrg } = await admin
        .from("organization_memberships")
        .select("id, role, is_active")
        .eq("organization_id", organizationId)
        .eq("user_id", supervisorUserId)
        .maybeSingle();
      if (existingInOrg?.is_active) {
        return json(
          { error: "This username already belongs to a member of this organization." },
          400,
        );
      }

      const { error: updateError } = await admin.auth.admin.updateUserById(supervisorUserId, {
        password,
        email_confirm: true,
        ban_duration: "none",
        user_metadata: { full_name: fullName, username },
      });
      if (updateError) {
        return json({ error: updateError.message }, 400);
      }

      const { error: profileError } = await admin
        .from("user_profiles")
        .update({ full_name: fullName, is_active: true })
        .eq("id", supervisorUserId);
      if (profileError) {
        throw profileError;
      }
    } else {
      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: { full_name: fullName, username },
      });
      if (createError || !created.user) {
        return json(
          { error: createError?.message ?? "Could not create login." },
          400,
        );
      }

      createdUserId = created.user.id;
      supervisorUserId = created.user.id;

      const { error: profileError } = await admin.from("user_profiles").upsert(
        { id: supervisorUserId, full_name: fullName, username, is_active: true },
        { onConflict: "id" },
      );
      if (profileError) {
        throw profileError;
      }
    }

    const { data: supervisorMembership, error: insertMembershipError } = await admin
      .from("organization_memberships")
      .insert({
        organization_id: organizationId,
        user_id: supervisorUserId,
        role: "supervisor",
        is_active: true,
      })
      .select("id")
      .single();
    if (insertMembershipError || !supervisorMembership) {
      throw insertMembershipError ?? new Error("Membership failed.");
    }

    for (const wid of uniqueWorksiteIds) {
      const { error: assignError } = await admin.rpc("admin_assign_supervisor_worksite", {
        p_organization_id: organizationId,
        p_supervisor_membership_id: supervisorMembership.id,
        p_worksite_id: wid,
      });
      if (assignError) {
        throw assignError;
      }
    }

    const { error: auditError } = await admin.from("audit_logs").insert({
      organization_id: organizationId,
      actor_id: user.id,
      action: "create_supervisor",
      entity_type: "user_profiles",
      entity_id: supervisorUserId,
      after_data: {
        username,
        full_name: fullName,
        worksite_ids: uniqueWorksiteIds,
        membership_id: supervisorMembership.id,
      },
    });
    if (auditError) {
      console.warn("audit_logs insert failed:", auditError.message);
    }

    return json({ user_id: supervisorUserId, membership_id: supervisorMembership.id });
  } catch (err) {
    if (createdUserId) {
      await admin.auth.admin.deleteUser(createdUserId).catch(() => undefined);
    }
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
