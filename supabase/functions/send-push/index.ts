import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

interface MessageRecord {
  id: string;
  circle_id: string;
  sender_id: string;
  receiver_id: string | null;
  content: string;
  image_url: string | null;
  attachment_type?: string | null;
  attachment_meta?: Record<string, unknown> | null;
  is_encrypted?: boolean;
}

interface WebhookPayload {
  type: string;
  table: string;
  record: MessageRecord;
}

interface ServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
}

const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const TOKEN_URI = "https://oauth2.googleapis.com/token";
const ANDROID_CHANNEL_ID = "family_hub_messages";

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

function buildBodyPreview(record: MessageRecord): string {
  if (record.is_encrypted === true) {
    return "🔒 New encrypted message";
  }
  const text = (record.content ?? "").trim();
  if (text.length > 0) {
    return text.length > 140 ? `${text.slice(0, 137)}...` : text;
  }
  switch (record.attachment_type) {
    case "audio":
      return "🎤 Voice note";
    case "video":
      return "🎥 Sent a video";
    case "file":
      return "📄 Sent a file";
    case "location":
      return "📍 Shared a location";
    case "contact":
      return "👤 Shared a contact";
    case "image":
      return "📷 Sent a photo";
    default:
      if (record.image_url) {
        return "Sent a photo";
      }
      return "New message";
  }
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
    console.error("[send-push] Unauthorized webhook call (secret mismatch)");
    return new Response(JSON.stringify({ error: "Unauthorized" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  const serviceAccountRaw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!serviceAccountRaw || !supabaseUrl || !serviceRoleKey) {
    console.error("[send-push] Missing required server environment variables");
    return new Response(
      JSON.stringify({ error: "Missing required server environment variables" }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }

  const payload: WebhookPayload = await req.json();
  const record = payload?.record;
  if (!record || !record.circle_id || !record.sender_id) {
    console.error("[send-push] Invalid message record:", JSON.stringify(payload));
    return new Response(JSON.stringify({ error: "Invalid message record" }), {
      status: 400,
      headers: { "Content-Type": "application/json" },
    });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  // 1. Fetch sender display name
  const { data: senderProfile, error: senderErr } = await supabase
    .from("profiles")
    .select("display_name")
    .eq("id", record.sender_id)
    .maybeSingle();

  if (senderErr) {
    console.error("[send-push] Error fetching sender profile:", senderErr);
  }

  const senderName =
    senderProfile?.display_name?.trim() || "Family Member";

  // 2. Collect recipient tokens
  let recipientCount = 0;
  const tokens: Array<{ userId: string; token: string }> = [];

  if (record.receiver_id) {
    if (record.receiver_id !== record.sender_id) {
      const { data: receiverProfile, error: receiverErr } = await supabase
        .from("profiles")
        .select("id, fcm_token")
        .eq("id", record.receiver_id)
        .maybeSingle();

      if (receiverErr) {
        console.error("[send-push] Error fetching DM receiver profile:", receiverErr);
      }

      if (receiverProfile) {
        recipientCount = 1;
        const hasToken = Boolean(receiverProfile.fcm_token);
        console.log(
          `[send-push] DM recipient=${receiverProfile.id} fcm_token_present=${hasToken}`,
        );
        if (receiverProfile.fcm_token) {
          tokens.push({
            userId: receiverProfile.id,
            token: receiverProfile.fcm_token,
          });
        }
      }
    }
  } else {
    const { data: memberRows, error: membersErr } = await supabase
      .from("circle_members")
      .select("user_id, profiles!inner(id, fcm_token)")
      .eq("circle_id", record.circle_id)
      .neq("user_id", record.sender_id);

    if (membersErr) {
      console.error("[send-push] Error fetching circle recipients:", membersErr);
    }

    recipientCount = memberRows?.length ?? 0;
    for (const row of memberRows ?? []) {
      const profile = row.profiles as unknown as {
        id: string;
        fcm_token: string | null;
      } | null;
      const userId = profile?.id ?? row.user_id;
      const hasToken = Boolean(profile?.fcm_token);
      console.log(
        `[send-push] Circle recipient=${userId} fcm_token_present=${hasToken}`,
      );
      if (profile?.fcm_token) {
        tokens.push({ userId: profile.id, token: profile.fcm_token });
      }
    }
  }

  console.log(
    `[send-push] message_id=${record.id} recipient_count=${recipientCount} tokens_present=${tokens.length}`,
  );

  if (tokens.length === 0) {
    console.log("[send-push] No FCM tokens available; skipping FCM send.");
    return new Response(
      JSON.stringify({ sent: 0, recipientCount, tokensPresent: 0 }),
      { status: 200, headers: { "Content-Type": "application/json" } },
    );
  }

  // 3. Send via FCM HTTP v1 API
  const serviceAccount: ServiceAccount = JSON.parse(serviceAccountRaw);
  const accessToken = await getGoogleAccessToken(serviceAccount);
  const fcmEndpoint =
    `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`;

  const title = record.receiver_id
    ? senderName
    : `Family Room • ${senderName}`;
  const body = buildBodyPreview(record);

  let sentCount = 0;
  const staleUserIds: string[] = [];
  const failures: Array<{ userId: string; status: number; error: unknown }> =
    [];

  for (const recipient of tokens) {
    const fcmRes = await fetch(fcmEndpoint, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        message: {
          token: recipient.token,
          notification: { title, body },
          data: {
            circle_id: record.circle_id,
            sender_id: record.sender_id,
            receiver_id: record.receiver_id ?? "",
            message_id: record.id,
          },
          android: {
            priority: "HIGH",
            notification: {
              channel_id: ANDROID_CHANNEL_ID,
            },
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
      `[send-push] FCM response user=${recipient.userId} status=${fcmRes.status} body=${rawBody}`,
    );

    if (fcmRes.ok) {
      sentCount++;
    } else {
      console.error(
        "[send-push] FCM send failed:",
        JSON.stringify({
          userId: recipient.userId,
          status: fcmRes.status,
          error: parsedBody,
        }),
      );
      failures.push({
        userId: recipient.userId,
        status: fcmRes.status,
        error: parsedBody,
      });
      if (isStaleTokenError(parsedBody)) {
        staleUserIds.push(recipient.userId);
      }
    }
  }

  // 4. Clean up stale FCM tokens
  if (staleUserIds.length > 0) {
    await supabase
      .from("profiles")
      .update({ fcm_token: null })
      .in("id", staleUserIds);
  }

  if (failures.length > 0) {
    return new Response(
      JSON.stringify({
        sent: sentCount,
        failed: failures.length,
        cleaned: staleUserIds.length,
        errors: failures,
      }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }

  return new Response(
    JSON.stringify({ sent: sentCount, cleaned: staleUserIds.length }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
});
