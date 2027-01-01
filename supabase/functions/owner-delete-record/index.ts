import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const allowedRecordTypes = new Set([
  "flight",
  "audit_log",
  "member_profile",
  "miles_balance",
  "miles_ledger",
  "passenger_badge",
  "ticket_inventory",
  "class_unlock",
  "vip_membership",
  "private_jet_request",
  "application",
  "shift",
  "aircraft_license",
  "payout_receipt",
  "rank",
  "system_setting",
]);

function respond(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function isObject(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

type DeletionRecord = {
  record_type: string;
  record_key: Record<string, unknown>;
};

type DeletionOutcome = DeletionRecord & {
  deleted: boolean;
  data?: unknown;
  error?: string;
};

function canonicalJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (isObject(value)) {
    return `{${Object.keys(value).sort().map((key) =>
      `${JSON.stringify(key)}:${canonicalJson(value[key])}`
    ).join(",")}}`;
  }
  return JSON.stringify(value) ?? "null";
}

function isExpectedDeletionError(message: string): boolean {
  return message.includes("required") || message.includes("allowlisted") ||
    message.includes("UUID") || message.includes("key must") ||
    message.includes("challenge") || message.includes("cannot delete") ||
    message.includes("cannot be deleted") || message.toLowerCase().includes("reassign");
}

function publicDeletionError(message: string): string {
  return message.includes("not found") || isExpectedDeletionError(message)
    ? message
    : "The record could not be deleted because it is referenced by other data or the request is no longer valid.";
}

async function readBodyLimited(request: Request): Promise<string> {
  const maximumBytes = 16_384;
  const contentLength = Number(request.headers.get("Content-Length"));
  if (Number.isFinite(contentLength) && contentLength > maximumBytes) {
    throw new RangeError("Request body is too large.");
  }
  const reader = request.body?.getReader();
  if (!reader) return "";
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    totalBytes += value.byteLength;
    if (totalBytes > maximumBytes) {
      await reader.cancel();
      throw new RangeError("Request body is too large.");
    }
    chunks.push(value);
  }
  const body = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    body.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder("utf-8", { fatal: true }).decode(body);
}

async function constantTimeEqual(left: string, right: string): Promise<boolean> {
  const encoder = new TextEncoder();
  const [leftHash, rightHash] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(left)),
    crypto.subtle.digest("SHA-256", encoder.encode(right)),
  ]);
  const a = new Uint8Array(leftHash);
  const b = new Uint8Array(rightHash);
  let difference = 0;
  for (let index = 0; index < a.length; index += 1) difference |= a[index] ^ b[index];
  return difference === 0;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") return respond(405, { error: "Use POST." });

  const authorization = request.headers.get("Authorization");
  const bearer = authorization?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer) return respond(401, { error: "A valid sign-in session is required." });

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const confirmationPassword = Deno.env.get("OWNER_CONFIRMATION_PASSWORD");
  if (!supabaseUrl || !anonKey || !serviceRoleKey) {
    return respond(503, { error: "The deletion service is not configured." });
  }

  let body: Record<string, unknown>;
  try {
    const raw = await readBodyLimited(request);
    const parsed: unknown = JSON.parse(raw);
    if (!isObject(parsed)) return respond(400, { error: "A JSON object is required." });
    body = parsed;
  } catch (error) {
    if (error instanceof RangeError) {
      return respond(413, { error: "Request body is too large." });
    }
    return respond(400, { error: "Request body must be valid JSON." });
  }

  const password = body.password;
  const reason = body.reason;
  if (typeof password !== "string" || password.length === 0 || password.length > 1024) {
    return respond(400, { error: "A valid confirmation password is required." });
  }
  if (typeof reason !== "string" || !reason.trim() || reason.trim().length > 300) {
    return respond(400, { error: "A reason of 1-300 characters is required." });
  }
  const batchRequested = Object.prototype.hasOwnProperty.call(body, "records");
  const rawRecords = batchRequested
    ? body.records
    : [{ record_type: body.record_type, record_key: body.record_key }];
  if (!Array.isArray(rawRecords) || rawRecords.length === 0 || rawRecords.length > 50) {
    return respond(400, { error: "Provide between 1 and 50 records." });
  }
  const records: DeletionRecord[] = [];
  const seenRecords = new Set<string>();
  for (const item of rawRecords) {
    if (!isObject(item)) return respond(400, { error: "Each record must be a JSON object." });
    const recordType = item.record_type;
    const recordKey = item.record_key;
    if (typeof recordType !== "string" || !allowedRecordTypes.has(recordType)) {
      return respond(400, { error: "Record type is not allowlisted." });
    }
    if (!isObject(recordKey)) return respond(400, { error: "record_key must be a JSON object." });
    const fingerprint = `${recordType}:${canonicalJson(recordKey)}`;
    if (seenRecords.has(fingerprint)) {
      return respond(400, { error: "The same record cannot be included more than once." });
    }
    seenRecords.add(fingerprint);
    records.push({ record_type: recordType, record_key: recordKey });
  }

  const callerClient = createClient(supabaseUrl, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${bearer}` } },
  });
  const { data: userData, error: userError } = await callerClient.auth.getUser(bearer);
  if (userError || !userData.user) {
    return respond(401, { error: "Sign-in session is invalid or expired." });
  }

  const { data: isOwner, error: ownerError } = await callerClient.rpc(
    "current_user_is_portal_owner",
  );
  if (ownerError || isOwner !== true) {
    return respond(403, { error: "Portal owner access required." });
  }
  if (!confirmationPassword?.trim()) {
    return respond(503, { error: "Owner deletion confirmation is not configured." });
  }

  const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: attemptAllowed, error: attemptError } = await serviceClient.rpc(
    "owner_delete_start_password_attempt",
    { p_owner_id: userData.user.id },
  );
  if (attemptError) {
    return respond(503, { error: "Unable to verify deletion rate limits." });
  }
  if (attemptAllowed !== true) {
    return respond(429, { error: "Too many failed confirmation attempts. Try again in 15 minutes." });
  }

  let passwordValid = false;
  try {
    passwordValid = await constantTimeEqual(password, confirmationPassword);
  } catch {
    await serviceClient.rpc("owner_delete_finish_password_attempt", {
      p_owner_id: userData.user.id,
      p_succeeded: false,
    });
    return respond(503, { error: "Unable to verify the confirmation password." });
  }

  const { error: finishError } = await serviceClient.rpc(
    "owner_delete_finish_password_attempt",
    { p_owner_id: userData.user.id, p_succeeded: passwordValid },
  );
  if (finishError) return respond(503, { error: "Unable to complete password verification." });
  if (!passwordValid) return respond(401, { error: "Confirmation password is incorrect." });

  const outcomes: DeletionOutcome[] = [];
  for (const record of records) {
    const { data: challengeId, error: challengeError } = await serviceClient.rpc(
      "owner_delete_issue_challenge",
      { p_owner_id: userData.user.id },
    );
    if (challengeError || typeof challengeId !== "string") {
      if (!batchRequested) {
        return respond(503, { error: "Unable to issue a deletion challenge." });
      }
      outcomes.push({
        ...record,
        deleted: false,
        error: "Unable to issue a deletion challenge for this record.",
      });
      continue;
    }

    const { data, error: deletionError } = await callerClient.rpc(
      "owner_delete_record",
      {
        record_type: record.record_type,
        record_key: record.record_key,
        reason: reason.trim(),
        challenge_id: challengeId,
      },
    );
    if (deletionError) {
      const message = deletionError.message ?? "";
      if (!batchRequested) {
        if (message.includes("not found")) return respond(404, { error: message });
        if (isExpectedDeletionError(message)) return respond(400, { error: message });
        return respond(409, { error: publicDeletionError(message) });
      }
      outcomes.push({ ...record, deleted: false, error: publicDeletionError(message) });
      continue;
    }
    outcomes.push({ ...record, deleted: true, data });
  }

  if (!batchRequested) return respond(200, { data: outcomes[0].data });
  const deletedCount = outcomes.filter((outcome) => outcome.deleted).length;
  return respond(200, {
    deleted_count: deletedCount,
    failed_count: outcomes.length - deletedCount,
    results: outcomes,
  });
});
