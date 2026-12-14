# Family Hub — Gemini API Assistant Setup

This guide covers configuring the **`gemini-assistant`** Supabase Edge Function powered by **`gemini-4-hydrogen`** and the **Interactions API** (`@google/genai`).

---

## Why a Supabase Edge Function?
- **Keeps your `GEMINI_API_KEY` secret**: Your API key stays on Supabase's server, never bundled into the Flutter `.env` asset.
- **Preserves End-to-End Encryption (E2EE)**: Messages remain encrypted in Postgres. Only the messages decrypted locally on your device that you explicitly choose to summarize or ask about are sent over HTTPS when you tap the **Gemini Assistant** button, and the Edge Function sets `store: false` on Gemini Interactions so chat transcripts are not retained server-side.
- **Circle Membership Verification**: Every request verifies the user's Supabase Auth JWT and checks `public.circle_members` before calling Gemini.

---

## 1. Get a Gemini API Key
1. Open [Google AI Studio](https://aistudio.google.com/) and create an API key.

---

## 2. Set Secret & Deploy `gemini-assistant`
Make sure the [Supabase CLI](https://supabase.com/docs/guides/cli) is installed and linked to your project (`lroziabydnvjfpyfabaw`):

```bash
# 1. Link project (if not already linked)
supabase link --project-ref lroziabydnvjfpyfabaw

# 2. Set the Gemini API key secret
supabase secrets set GEMINI_API_KEY="your-gemini-api-key-here"

# 3. Deploy the Edge Function (auth & circle membership are verified inside the function)
supabase functions deploy gemini-assistant --no-verify-jwt
```

---

## 3. Using the Features in Family Hub
1. **Chat Catch-Up & Ask/Draft**: Open any **Family Room** or **1-on-1 DM** and tap the **Sparkle (`✦`)** button in the top bar to:
   - Summarize recent messages and key highlights
   - Add extracted chores or groceries straight to **Shared Lists** in one tap
   - Pin durable reference details (Wi-Fi, bills, schedules) to the **Board** in one tap
   - Ask questions about the chat or draft a reply into the message composer
2. **Smart List Generator**: Open the **Lists** tab and tap the **Sparkle (`✦`)** button next to the add bar to turn a meal idea, trip plan, or pasted recipe/note into a ready-to-save checklist.
