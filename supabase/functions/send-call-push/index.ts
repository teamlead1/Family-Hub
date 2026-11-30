import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

interface CallSessionRecord {
  id: string;
  circle_id: string;
  caller_id: string;
  callee_id: string;
  call_type: string;
  status: string;
}

interface WebhookPayload {
  type: string;
  table: string;
  record: CallSessionRecord;
  old_record?: CallSessionRecord | null;
}

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const TOKEN_URI = "https://oauth2.googleapis.com/token";

function base64UrlEncode(input: Uint8Array | string): string {
  const bytes =
    typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const byte of bytes) {
    binary += String.fromCharCode(byte);
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const cleaned = pem
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");
  const binary = atob(cleaned);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

async function getGoogleAccessToken(sa: ServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claimSet = base64UrlEncode(
    JSON.stringify({
      iss: sa.client_email,
      scope: FCM_SCOPE,
      aud: TOKEN_URI,
      iat: now,
      exp: now + 3600,
    }),
  );

  const signingInput = `${header}.${claimSet}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );

  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(signingInput),
  );

  const jwt = `${signingInput}.${base64UrlEncode(new Uint8Array(signature))}`;

  const tokenRes = await fetch(TOKEN_URI, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });

  if (!tokenRes.ok) {
    const errText = await tokenRes.text();
    throw new Error(`Google OAuth2 token error: ${tokenRes.status} ${errText}`);
  }

  const tokenJson = await tokenRes.json();
  return tokenJson.access_token as string;
}

function isStaleTokenError(errorBody: unknown): boolean {
  const serialized = JSON.stringify(errorBody ?? {});
  return (
    serialized.includes("UNREGISTERED") ||
    serialized.includes("INVALID_ARGUMENT")
  );
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const expectedSecret = Deno.env.get("WEBHOOK_SECRET");
  const receivedSecret = req.headers.get("x-webhook-secret");
  if (!expectedSecret || receivedSecret !== expectedSecret) {
    console.error("[send-call-push] Unauthorized webhook call (secret mismatch)");
    return new Response(JSON.stringify({ error: "Unauthorized" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  const serviceAccountRaw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!serviceAccountRaw || !supabaseUrl || !serviceRoleKey) {
    console.error("[send-call-push] Missing required server environment variables");
    return new Response(
      JSON.stringify({ error: "Missing required server environment variables" }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }

  const payload: WebhookPayload = await req.json();
  const record = payload?.record;
  if (!record || !record.id || !record.caller_id || !record.callee_id) {
    console.error("[send-call-push] Invalid call record:", JSON.stringify(payload));
    return new Response(JSON.stringify({ error: "Invalid call record" }), {
      status: 400,
      headers: { "Content-Type": "application/json" },
    });
  }

  const eventType = payload.type?.toUpperCase();
  const isIncoming = eventType === "INSERT" && record.status === "ringing";
  const isDismiss =
    eventType === "UPDATE" &&
    (record.status === "ended" ||
      record.status === "missed" ||
      record.status === "declined");

  if (!isIncoming && !isDismiss) {
    console.log(
      `[send-call-push] Ignored event=${eventType} status=${record.status} call_id=${record.id}`,
    );
    return new Response(JSON.stringify({ ignored: true }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  // Fetch callee FCM token
  const { data: calleeProfile, error: calleeErr } = await supabase
    .from("profiles")
    .select("id, fcm_token")
    .eq("id", record.callee_id)
    .maybeSingle();

  if (calleeErr) {
    console.error("[send-call-push] Error fetching callee profile:", calleeErr);
  }

  const recipientCount = calleeProfile ? 1 : 0;
  const fcmToken = calleeProfile?.fcm_token ?? null;
  console.log(
    `[send-call-push] event=${eventType} status=${record.status} call_id=${record.id} callee_id=${record.callee_id} recipient_count=${recipientCount} fcm_token_present=${Boolean(fcmToken)}`,
  );

  if (!fcmToken) {
    console.log(
      `[send-call-push] Missing fcm_token for callee_id=${record.callee_id}; skipping FCM send.`,
    );
    return new Response(
      JSON.stringify({ sent: 0, recipientCount, fcmTokenPresent: false }),
      { status: 200, headers: { "Content-Type": "application/json" } },
    );
  }

  let dataPayload: Record<string, string>;
  if (isIncoming) {
    const { data: callerProfile } = await supabase
      .from("profiles")
      .select("display_name, avatar_url")
      .eq("id", record.caller_id)
      .maybeSingle();

    const callerName =
      callerProfile?.display_name?.trim() || "Family Member";
    const callerAvatar = callerProfile?.avatar_url ?? "";

    dataPayload = {
      type: "incoming_call",
      call_id: record.id,
      circle_id: record.circle_id,
      caller_id: record.caller_id,
      caller_name: callerName,
      caller_avatar: callerAvatar,
      call_type: record.call_type,
    };
  } else {
    dataPayload = {
      type: "call_ended",
      call_id: record.id,
    };
  }

  const serviceAccount: ServiceAccount = JSON.parse(serviceAccountRaw);
  const accessToken = await getGoogleAccessToken(serviceAccount);
  const fcmEndpoint =
    `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;

  // Data-only high-priority payload (no `notification` block so Android invokes
  // FirebaseMessaging.onBackgroundMessage even when backgrounded/terminated).
  const fcmRes = await fetch(fcmEndpoint, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      message: {
        token: fcmToken,
        data: dataPayload,
        android: {
          priority: "HIGH",
          ttl: "45s",
        },
      },
    }),
  });

  const rawBody = await fcmRes.text();
  let parsedBody: unknown = rawBody;
  try {
    parsedBody = rawBody ? JSON.parse(rawBody) : {};
  } catch {
    // Preserve raw response text when non-JSON.
  }

  console.log(
    `[send-call-push] FCM response callee=${record.callee_id} status=${fcmRes.status} body=${rawBody}`,
  );

  if (!fcmRes.ok) {
    console.error(
      "[send-call-push] Call FCM send failed:",
      JSON.stringify({
        calleeId: record.callee_id,
        callId: record.id,
        status: fcmRes.status,
        error: parsedBody,
      }),
    );

    if (isStaleTokenError(parsedBody)) {
      await supabase
        .from("profiles")
        .update({ fcm_token: null })
        .eq("id", record.callee_id);
    }

    return new Response(
      JSON.stringify({
        sent: 0,
        fcmStatus: fcmRes.status,
        error: parsedBody,
      }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }

  return new Response(JSON.stringify({ sent: 1, type: dataPayload.type }), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
});
