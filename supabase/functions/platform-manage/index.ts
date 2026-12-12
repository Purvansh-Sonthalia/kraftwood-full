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
const ROLES = new Set(["owner", "admin", "supervisor"]);

type Body = {
  organization_id?: string;
  username?: string;
  password?: string;
  full_name?: string;
  role?: string;
  worksite_id?: string | null;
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

    const {
      data: { user },
      error: userError,
    } = await admin.auth.getUser(jwt);
    if (userError || !user) {
      return json({ error: "Invalid session." }, 401);
    }

    const { data: platformRow, error: paError } = await admin
      .from("platform_admins")
      .select("user_id")
      .eq("user_id", user.id)
      .maybeSingle();
    if (paError) {
      return json({ error: paError.message }, 400);
    }
    if (!platformRow) {
      return json({ error: "Platform admin access required." }, 403);
    }

    const body = (await req.json()) as Body;
    const username = body.username?.trim().toLowerCase() ?? "";
    const password = body.password ?? "";
    const fullName = body.full_name?.trim() ?? "";
    const organizationId = body.organization_id?.trim() ?? "";
    const role = body.role?.trim().toLowerCase() ?? "";
    const worksiteId = body.worksite_id?.trim() || null;

    if (!username || !password || !fullName || !organizationId || !role) {
      return json(
        { error: "Username, password, full name, organization, and role are required." },
        400,
      );
    }
    if (!USERNAME_RE.test(username)) {
      return json({ error: "Invalid username." }, 400);
    }
    if (!ROLES.has(role)) {
      return json({ error: "Invalid role." }, 400);
    }
    if (!UUID_RE.test(organizationId) || (worksiteId && !UUID_RE.test(worksiteId))) {
      return json({ error: "Invalid organization or worksite id." }, 400);
    }
    if (password.length < 8) {
      return json({ error: "Password must be at least 8 characters." }, 400);
    }

    const { data: org, error: orgError } = await admin
      .from("organizations")
      .select("id")
      .eq("id", organizationId)
      .maybeSingle();
    if (orgError || !org) {
      return json({ error: "Organization not found." }, 400);
    }

    if (worksiteId) {
      const { data: site, error: siteError } = await admin
        .from("worksites")
        .select("id")
        .eq("id", worksiteId)
        .eq("organization_id", organizationId)
        .maybeSingle();
      if (siteError || !site) {
        return json({ error: "Worksite not found in this organization." }, 400);
      }
    }

    const email = `${username}@${AUTH_EMAIL_DOMAIN}`;

    const { data: existingProfile } = await admin
      .from("user_profiles")
      .select("id")
      .eq("username", username)
      .maybeSingle();

    let userId = existingProfile?.id ?? null;

    if (!userId) {
      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: { full_name: fullName, username },
      });
      if (createError || !created.user) {
        return json({ error: createError?.message ?? "Could not create login." }, 400);
      }
      createdUserId = created.user.id;
      userId = created.user.id;

      const { error: profileError } = await admin.from("user_profiles").insert({
        id: userId,
        full_name: fullName,
        username,
        is_active: true,
      });
      if (profileError) {
        throw profileError;
      }
    } else {
      await admin.auth.admin.updateUserById(userId, { password });
      await admin
        .from("user_profiles")
        .update({ full_name: fullName, is_active: true })
        .eq("id", userId);
    }

    const { data: existingMembership } = await admin
      .from("organization_memberships")
      .select("id")
      .eq("organization_id", organizationId)
      .eq("user_id", userId)
      .maybeSingle();

    let membershipId: string;
    if (existingMembership?.id) {
      const { error: updErr } = await admin
        .from("organization_memberships")
        .update({ role, is_active: true })
        .eq("id", existingMembership.id);
      if (updErr) throw updErr;
      membershipId = existingMembership.id;
    } else {
      const { data: inserted, error: insertMembershipError } = await admin
        .from("organization_memberships")
        .insert({
          organization_id: organizationId,
          user_id: userId,
          role,
          is_active: true,
        })
        .select("id")
        .single();
      if (insertMembershipError || !inserted) {
        throw insertMembershipError ?? new Error("Membership failed.");
      }
      membershipId = inserted.id;
    }

    if (role === "supervisor" && worksiteId) {
      const { error: assignError } = await admin.rpc("admin_assign_supervisor_worksite", {
        p_organization_id: organizationId,
        p_supervisor_membership_id: membershipId,
        p_worksite_id: worksiteId,
      });
      if (assignError) {
        throw assignError;
      }
    }

    return json({ user_id: userId, membership_id: membershipId });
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
