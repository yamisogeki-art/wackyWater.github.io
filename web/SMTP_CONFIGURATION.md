# Wacky Water SMTP Configuration

This document provides instructions for configuring Gmail SMTP secrets in Supabase for **Email Verification (Registration/KYC)** and **Forgot Password Reset OTPs**.

---

## 1. Provided SMTP Credentials
- **`SMTP_USER`**: `montigojabber5@gmail.com`
- **`SMTP_PASS`**: `<your-16-character-gmail-app-password>` (Google App Password)
- **`MAIL_FROM_NAME`**: `Wacky Water`
- **`SMTP_HOST`**: `smtp.gmail.com` (Default)
- **`SMTP_PORT`**: `465` (SSL, Default)

---

## 2. How to Set Secrets in Supabase Dashboard (Recommended)

1. Go to your **[Supabase Dashboard](https://supabase.com/dashboard)**.
2. Select your project: **`hsrsuuyqqtyqeutcvorp`**.
3. In the left navigation sidebar, click **Edge Functions**.
4. Click **Secrets** (or **Manage Secrets**).
5. Add the following 3 Environment Variables / Secrets:

| Secret Name | Secret Value |
| :--- | :--- |
| **`SMTP_USER`** | `montigojabber5@gmail.com` |
| **`SMTP_PASS`** | `<your-16-character-gmail-app-password>` |
| **`MAIL_FROM_NAME`** | `Wacky Water` |

6. Click **Save**.

---

## 3. How to Set Secrets via Supabase CLI (Alternative)

If you use the Supabase CLI on your command line, run:

```bash
supabase secrets set SMTP_USER=montigojabber5@gmail.com
supabase secrets set SMTP_PASS=<your-16-character-gmail-app-password>
supabase secrets set MAIL_FROM_NAME="Wacky Water"
```

---

## 4. How the Edge Function Uses These Secrets

The `send-email-otp` Edge Function in `supabase/functions/send-email-otp/index.ts` automatically reads these environment variables:

```typescript
const user = Deno.env.get("SMTP_USER");       // montigojabber5@gmail.com
const pass = Deno.env.get("SMTP_PASS");       // <your-16-character-gmail-app-password>
const fromName = Deno.env.get("MAIL_FROM_NAME") ?? "Wacky Water";

const transporter = nodemailer.createTransport({
  host: "smtp.gmail.com",
  port: 465,
  secure: true,
  auth: { user, pass },
});
```

Whenever a user requests a 6-digit registration verification code or forgot password OTP in the app, Supabase immediately sends an email from **Wacky Water <montigojabber5@gmail.com>** with the code!
