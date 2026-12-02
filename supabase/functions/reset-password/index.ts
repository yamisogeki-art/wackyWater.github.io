// supabase/functions/reset-password/index.ts
// Sets a new password after the person proved they own the email (code from send-email-otp
// with purpose "reset", checked by verify-email-otp, which returned `token`).

import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Content-Type": "application/json",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: cors });

async function sha256Hex(text: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
const pepper = () => Deno.env.get("OTP_PEPPER") ?? Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // deno-lint-ignore no-explicit-any
  let body: any;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Invalid request." }, 400);
  }
  const email = String(body.email ?? "").trim().toLowerCase();
  const token = String(body.token ?? "");
  const password = String(body.new_password ?? "");

  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return json({ error: "Please enter a valid email address." }, 400);
  if (!token) return json({ error: "Please verify the code from your email first." }, 403);
  if (
    password.length < 8 || !/[A-Z]/.test(password) || !/[a-z]/.test(password) ||
    !/[0-9]/.test(password) || !/[^A-Za-z0-9]/.test(password)
  ) {
    return json({
      error: "Use at least 8 characters with an uppercase letter, a lowercase letter, a number and a special character.",
    }, 400);
  }

  try {
    const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

    const tokenHash = await sha256Hex(`${email}:${token}:${pepper()}`);
    const { data: row } = await admin
      .from("email_otps")
      .select("id")
      .eq("email", email)
      .eq("purpose", "reset")
      .eq("token_hash", tokenHash)
      .not("verified_at", "is", null)
      .is("used_at", null)
      .gt("token_expires_at", new Date().toISOString())
      .maybeSingle();
    if (!row) return json({ error: "Your reset code has expired. Please start again." }, 403);

    const { data: userId } = await admin.rpc("user_id_by_email", { p_email: email });
    if (!userId) return json({ error: "We could not find that account." }, 404);

    const { error } = await admin.auth.admin.updateUserById(userId as string, { password });
    if (error) {
      const msg = error.message.toLowerCase();
      if (msg.includes("password") || msg.includes("weak") || msg.includes("pwned")) {
        return json({ error: "That password is not allowed. Please choose a different, stronger one." }, 400);
      }
      console.error("updateUserById failed:", error.message);
      return json({ error: "Could not change the password. Please try again." }, 500);
    }

    await admin.from("email_otps").update({ used_at: new Date().toISOString() }).eq("id", row.id);
    return json({ ok: true });
  } catch (e) {
    console.error("reset-password error:", e);
    return json({ error: "Something went wrong. Please try again." }, 500);
  }
});
