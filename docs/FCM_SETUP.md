# Family Hub — FCM Push Notifications Setup

This guide covers configuring Firebase Cloud Messaging (FCM HTTP v1) for the **Family Hub** Android app and deploying the `send-push` Supabase Edge Function.

---

## 1. Place `google-services.json` (Firebase Console)
1. Open the [Firebase Console](https://console.firebase.google.com/) and create (or select) your project.
2. Add an **Android app** with package name:
   ```
   com.familyhub.family_hub
   ```
3. Download **`google-services.json`** and place it at:
   ```
   android/app/google-services.json
   ```
   *(The Gradle build automatically applies `com.google.gms.google-services` when this file is present.)*

---

## 2. Generate Firebase Service Account JSON
1. In Firebase Console → **Project Settings** (gear icon) → **Service accounts**.
2. Click **Generate new private key** and save the `.json` file locally (do **not** commit it to Git).

---

## 3. Set Secrets & Deploy `send-push` Edge Function
Make sure the [Supabase CLI](https://supabase.com/docs/guides/cli) is installed and linked to your project (`lroziabydnvjfpyfabaw`):

```bash
# 1. Link project (if not already linked)
supabase link --project-ref lroziabydnvjfpyfabaw

# 2. Set secrets
supabase secrets set WEBHOOK_SECRET="replace-with-a-strong-random-secret"
supabase secrets set FIREBASE_SERVICE_ACCOUNT_JSON="$(cat path/to/firebase-service-account.json)"

# 3. Deploy the Edge Functions (--no-verify-jwt because Database Webhooks authenticate via x-webhook-secret)
supabase functions deploy send-push --no-verify-jwt
supabase functions deploy send-call-push --no-verify-jwt
```

---

## 4. Create the Supabase Database Webhooks
1. Open your Supabase Dashboard:
   `https://supabase.com/dashboard/project/lroziabydnvjfpyfabaw`
2. Go to **Database → Webhooks** → **Create a new hook**.
3. **Chat Message Push Webhook**:
   - **Name**: `send_push_on_message`
   - **Table**: `public.messages`
   - **Events**: Check **Insert** only
   - **Type**: `Supabase Edge Functions` → `send-push`
   - **HTTP Headers**:
     - `Content-Type`: `application/json`
     - `x-webhook-secret`: `<exact value of WEBHOOK_SECRET from step 3>`
4. **Incoming Call Ringing Push Webhook**:
   - **Name**: `send_call_push_on_call_session`
   - **Table**: `public.call_sessions`
   - **Events**: Check **Insert** and **Update**
   - **Type**: `Supabase Edge Functions` → `send-call-push`
   - **HTTP Headers**:
     - `Content-Type`: `application/json`
     - `x-webhook-secret`: `<exact value of WEBHOOK_SECRET from step 3>`
5. Click **Create webhook** for both.

---

## 5. Rebuild & Test
1. Rebuild the Android app (`flutter run` or `flutter build apk --release`) after placing `android/app/google-services.json`.
2. Sign in on two devices (or one device signed out/backgrounded) and send a message in **Family Room** or a **1-on-1 DM** to verify push delivery and tap-to-open navigation.
