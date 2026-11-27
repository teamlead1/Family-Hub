import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

interface MessageRecord {
  id: string;
  circle_id: string;
  sender_id: string;
  receiver_id: string | null;
  content: string;
  image_url: string | null;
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
  const text = (record.content ?? "").trim();
  if (text.length > 0) {
    return text.length > 140 ? `${text.slice(0, 137)}...` : text;
  }
  if (record.image_url) {
    return "Sent a photo";
  }
  return "New message";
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
    return new Response(JSON.stringify({ error: "Unauthorized" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  const serviceAccountRaw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

  if (!serviceAccountRaw || !supabaseUrl || !serviceRoleKey) {
    return new Response(
      JSON.stringify({ error: "Missing required server environment variables" }),
      { status: 500, headers: { "Content-Type": "application/json" } },
    );
  }

  const payload: WebhookPayload = await req.json();
  const record = payload?.record;
  if (!record || !record.circle_id || !record.sender_id) {
    return new Response(JSON.stringify({ error: "Invalid message record" }), {
      status: 400,
      headers: { "Content-Type": "application/json" },
    });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey);

  // 1. Fetch sender display name
  const { data: senderProfile } = await supabase
    .from("profiles")
    .select("display_name")
    .eq("id", record.sender_id)
    .maybeSingle();

  const senderName =
    senderProfile?.display_name?.trim() || "Family Member";

  // 2. Collect recipient tokens
  const tokens: Array<{ userId: string; token: string }> = [];

  if (record.receiver_id) {
    if (record.receiver_id !== record.sender_id) {
      const { data: receiverProfile } = await supabase
        .from("profiles")
        .select("id, fcm_token")
        .eq("id", record.receiver_id)
        .maybeSingle();

      if (receiverProfile?.fcm_token) {
        tokens.push({
          userId: receiverProfile.id,
          token: receiverProfile.fcm_token,
        });
      }
    }
  } else {
    const { data: memberRows } = await supabase
      .from("circle_members")
      .select("user_id, profiles!inner(id, fcm_token)")
      .eq("circle_id", record.circle_id)
      .neq("user_id", record.sender_id);

    for (const row of memberRows ?? []) {
      const profile = row.profiles as unknown as {
        id: string;
        fcm_token: string | null;
      } | null;
      if (profile?.fcm_token) {
        tokens.push({ userId: profile.id, token: profile.fcm_token });
      }
    }
  }

  if (tokens.length === 0) {
    return new Response(JSON.stringify({ sent: 0 }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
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
            priority: "high",
            notification: {
              channel_id: ANDROID_CHANNEL_ID,
            },
          },
        },
      }),
    });

    if (fcmRes.ok) {
      sentCount++;
    } else {
      const errJson = await fcmRes.json().catch(() => ({}));
      if (isStaleTokenError(errJson)) {
        staleUserIds.push(recipient.userId);
      } else {
        console.error("FCM send failed:", fcmRes.status, errJson);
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

  return new Response(
    JSON.stringify({ sent: sentCount, cleaned: staleUserIds.length }),
    { status: 200, headers: { "Content-Type": "application/json" } },
  );
});
