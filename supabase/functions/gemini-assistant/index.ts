import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { GoogleGenAI } from "npm:@google/genai@^3.8.0";

const GEMINI_MODEL = "gemini-4-hydrogen";
const MAX_CHAT_MESSAGES = 60;
const MAX_MESSAGE_CHARS = 800;

const corsHeaders: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

interface ChatMessageInput {
  sender: string;
  timestamp?: string;
  text: string;
}

interface RequestPayload {
  action?: "summarize_chat" | "generate_list" | "ask_chat";
  circleId?: string;
  circleName?: string;
  roomTitle?: string;
  messages?: ChatMessageInput[];
  prompt?: string;
  selectedList?: string;
  availableLists?: string[];
  existingItems?: string[];
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

function formatTranscript(messages: ChatMessageInput[]): string {
  const sliced = messages.slice(-MAX_CHAT_MESSAGES);
  return sliced
    .map((m) => {
      const sender = (m.sender ?? "Family Member").trim() || "Family Member";
      const ts = m.timestamp ? `[${m.timestamp}] ` : "";
      const text = (m.text ?? "").trim().slice(0, MAX_MESSAGE_CHARS);
      return `${ts}${sender}: ${text}`;
    })
    .filter((line) => line.length > 0)
    .join("\n");
}

function extractInteractionError(interaction: {
  status?: string;
  errors?: Array<{ message?: string }>;
}): string | null {
  if (interaction.errors && interaction.errors.length > 0) {
    const joined = interaction.errors
      .map((e) => (e?.message ?? "").trim())
      .filter((m) => m.length > 0)
      .join("; ");
    if (joined) return joined;
  }
  if (interaction.status === "failed") {
    return "Gemini interaction failed before returning a response.";
  }
  return null;
}

function parseInteractionJson<T>(interaction: {
  status?: string;
  errors?: Array<{ message?: string }>;
  output_text?: string | null;
}): T {
  const interactionError = extractInteractionError(interaction);
  if (interactionError) {
    throw new Error(interactionError);
  }
  let raw = (interaction.output_text ?? "").trim();
  if (raw.startsWith("```")) {
    raw = raw
      .replace(/^```(?:json)?\s*/i, "")
      .replace(/\s*```$/, "")
      .trim();
  }
  if (!raw) {
    throw new Error("Empty response from Gemini.");
  }
  return JSON.parse(raw) as T;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ error: "Method Not Allowed" }, 405);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const geminiApiKey = Deno.env.get("GEMINI_API_KEY");

  if (!supabaseUrl || !serviceRoleKey) {
    return jsonResponse(
      { error: "Missing Supabase server environment variables." },
      500,
    );
  }

  if (!geminiApiKey) {
    return jsonResponse(
      {
        code: "GEMINI_NOT_CONFIGURED",
        error:
          "GEMINI_API_KEY is not configured on the server yet. See docs/GEMINI_SETUP.md.",
      },
      503,
    );
  }

  const authHeader = req.headers.get("Authorization") ?? "";
  const token = authHeader.replace(/^Bearer\s+/i, "").trim();
  if (!token) {
    return jsonResponse({ error: "Missing Authorization bearer token." }, 401);
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser(token);

  if (authError || !user) {
    return jsonResponse({ error: "Invalid or expired session." }, 401);
  }

  let payload: RequestPayload;
  try {
    payload = (await req.json()) as RequestPayload;
  } catch {
    return jsonResponse({ error: "Invalid JSON request body." }, 400);
  }

  const circleId = (payload.circleId ?? "").trim();
  if (!circleId) {
    return jsonResponse({ error: "circleId is required." }, 400);
  }

  const { data: membership, error: memberError } = await supabase
    .from("circle_members")
    .select("user_id")
    .eq("circle_id", circleId)
    .eq("user_id", user.id)
    .maybeSingle();

  if (memberError || !membership) {
    return jsonResponse(
      { error: "You are not a member of this circle." },
      403,
    );
  }

  const ai = new GoogleGenAI({ apiKey: geminiApiKey });
  const action = payload.action;

  try {
    if (action === "summarize_chat") {
      const messages = Array.isArray(payload.messages) ? payload.messages : [];
      const transcript = formatTranscript(messages);
      if (!transcript) {
        return jsonResponse(
          { error: "No text messages available to summarize." },
          400,
        );
      }

      const availableLists =
        Array.isArray(payload.availableLists) &&
          payload.availableLists.length > 0
          ? payload.availableLists.join(", ")
          : "Groceries, To-Dos";
      const roomContext = payload.roomTitle?.trim() || "Family Room";
      const circleName = payload.circleName?.trim() || "Family Circle";

      const interaction = await ai.interactions.create({
        model: GEMINI_MODEL,
        store: false,
        system_instruction:
          "You are Family Hub's helpful family assistant. Summarize the provided family chat transcript accurately and concisely without inventing facts. Extract concrete shopping/chore items for shared lists, and only suggest pinning a note to the family Board when the chat contains durable reference info (Wi-Fi credentials, bills, addresses, emergency info, or important dates/schedules).",
        input:
          `Circle: ${circleName}\nRoom: ${roomContext}\nExisting Lists: ${availableLists}\n\nRecent Messages:\n${transcript}`,
        response_format: {
          type: "text",
          mime_type: "application/json",
          schema: {
            type: "object",
            properties: {
              summary: {
                type: "string",
                description:
                  "A warm, concise 2-4 sentence summary of the conversation.",
              },
              highlights: {
                type: "array",
                items: { type: "string" },
                description:
                  "Up to 5 short bullet points capturing key updates or decisions.",
              },
              suggested_list_items: {
                type: "array",
                description:
                  "Actionable errands, chores, or groceries mentioned in chat.",
                items: {
                  type: "object",
                  properties: {
                    label: {
                      type: "string",
                      description: "Short checklist item label.",
                    },
                    list_name: {
                      type: "string",
                      description:
                        "Best matching list name (e.g., Groceries or To-Dos).",
                    },
                  },
                  required: ["label", "list_name"],
                },
              },
              suggested_pin: {
                type: "object",
                description:
                  "Optional durable info card to pin on the Board. Set should_pin=false when nothing warrants pinning.",
                properties: {
                  should_pin: { type: "boolean" },
                  title: { type: "string" },
                  category: {
                    type: "string",
                    enum: ["Wi-Fi", "Bills", "Emergency", "General"],
                  },
                  body: { type: "string" },
                },
                required: ["should_pin", "title", "category", "body"],
              },
            },
            required: [
              "summary",
              "highlights",
              "suggested_list_items",
              "suggested_pin",
            ],
          },
        },
      });

      const parsed = parseInteractionJson<Record<string, unknown>>(interaction);
      return jsonResponse({ model: GEMINI_MODEL, data: parsed });
    }

    if (action === "generate_list") {
      const prompt = (payload.prompt ?? "").trim();
      if (!prompt) {
        return jsonResponse({ error: "prompt is required." }, 400);
      }

      const selectedList = (payload.selectedList ?? "Groceries").trim() ||
        "Groceries";
      const existingItems = Array.isArray(payload.existingItems)
        ? payload.existingItems
          .map((item) => (typeof item === "string" ? item.trim() : ""))
          .filter((item) => item.length > 0)
          .slice(0, 50)
        : [];
      const existingContext = existingItems.length > 0
        ? `\nAlready on ${selectedList} (avoid repeating unless specifically requested): ${existingItems.join(", ")}`
        : "";

      const interaction = await ai.interactions.create({
        model: GEMINI_MODEL,
        store: false,
        system_instruction:
          "You turn natural-language family plans, recipes, trip ideas, or pasted notes into clean, concise, actionable checklist items. Keep each item short (2-7 words) and avoid duplicates.",
        input:
          `Target list: ${selectedList}${existingContext}\nUser request:\n${prompt.slice(0, 2000)}`,
        response_format: {
          type: "text",
          mime_type: "application/json",
          schema: {
            type: "object",
            properties: {
              list_title: {
                type: "string",
                description: "Short title describing the generated items.",
              },
              items: {
                type: "array",
                items: { type: "string" },
                description: "Up to 20 concise checklist items.",
              },
            },
            required: ["list_title", "items"],
          },
        },
      });

      const parsed = parseInteractionJson<Record<string, unknown>>(interaction);
      return jsonResponse({ model: GEMINI_MODEL, data: parsed });
    }

    if (action === "ask_chat") {
      const question = (payload.prompt ?? "").trim();
      if (!question) {
        return jsonResponse({ error: "prompt is required." }, 400);
      }

      const messages = Array.isArray(payload.messages) ? payload.messages : [];
      const transcript = formatTranscript(messages);
      const roomContext = payload.roomTitle?.trim() || "Family Room";

      const interaction = await ai.interactions.create({
        model: GEMINI_MODEL,
        store: false,
        system_instruction:
          "You are Family Hub's helpful family assistant. Answer the user's question clearly using the provided chat context when relevant. If the user asks to draft a message or reply, provide a natural, warm ready-to-send draft in suggested_reply; otherwise leave suggested_reply empty.",
        input:
          `Room: ${roomContext}\n\nRecent Messages:\n${transcript || "(No recent messages)"}\n\nUser Question / Request:\n${question.slice(0, 1500)}`,
        response_format: {
          type: "text",
          mime_type: "application/json",
          schema: {
            type: "object",
            properties: {
              answer: {
                type: "string",
                description: "Helpful, concise response to the user.",
              },
              suggested_reply: {
                type: "string",
                description:
                  "Optional message draft ready to paste into chat, or empty string.",
              },
            },
            required: ["answer", "suggested_reply"],
          },
        },
      });

      const parsed = parseInteractionJson<Record<string, unknown>>(interaction);
      return jsonResponse({ model: GEMINI_MODEL, data: parsed });
    }

    return jsonResponse(
      {
        error:
          "Unsupported action. Expected summarize_chat, generate_list, or ask_chat.",
      },
      400,
    );
  } catch (err) {
    console.error("[gemini-assistant] Error:", err);
    const message = err instanceof Error ? err.message : "Gemini request failed";
    return jsonResponse({ error: message }, 502);
  }
});
