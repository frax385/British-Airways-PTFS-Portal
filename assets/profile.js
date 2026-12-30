document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession } = window.BA;
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Login with Discord to view your profile.", true);
    qs("#passes").innerHTML = '<div class="card empty-state"><strong>Sign in to view your passes</strong>Your profile and boarding passes are available after Discord login.</div>';
    return;
  }
  const { data: user, error } = await db.from("users").select("roblox_username").eq("id", session.user.id).single();
  if (error) return showMessage(qs("#global-message"), error.message, true);
  qs("#roblox").value = user.roblox_username || "";
  qs("#profile-form").addEventListener("submit", async event => {
    event.preventDefault();
    const { error: saveError } = await db.from("users").update({ roblox_username: qs("#roblox").value.trim() }).eq("id", session.user.id);
    showMessage(qs("#profile-message"), saveError ? saveError.message : "Profile saved.", Boolean(saveError));
  });
  qs("#sync-roles").addEventListener("click", async () => {
    const { error: syncError } = await db.rpc("sync_user_roles", { target_user: session.user.id });
    showMessage(qs("#profile-message"), syncError ? syncError.message : "Role sync queued.", Boolean(syncError));
  });
  const { data: passes, error: passError } = await db.from("bookings")
    .select("flight:flights(flight_number,origin,destination,departure_at),ticket_class,seat_number,boarding_code,status,booked_at")
    .eq("user_id", session.user.id).order("booked_at", { ascending: false });
  if (passError) return showMessage(qs("#global-message"), passError.message, true);
  qs("#passes").innerHTML = passes.length ? passes.map(pass => `<article class="card boarding-pass interactive-card">
    <div class="boarding-pass-main"><div class="boarding-pass-header"><div><p class="eyebrow">${escapeHtml(pass.flight?.flight_number || "Flight")}</p><h2>${escapeHtml(pass.flight?.origin || "")} <span aria-hidden="true">→</span> ${escapeHtml(pass.flight?.destination || "")}</h2></div>
      <span class="status-pill status-${pass.status.toLowerCase()}">${escapeHtml(pass.status)}</span></div>
      <div class="boarding-pass-details"><span><small>Passenger</small><strong>${escapeHtml(user.roblox_username || "Add username")}</strong></span><span><small>Cabin</small><strong>${escapeHtml(pass.ticket_class)}</strong></span><span><small>Seat</small><strong class="tabular-nums">${escapeHtml(pass.seat_number)}</strong></span><span><small>Departure</small><strong class="tabular-nums">${pass.flight?.departure_at ? new Date(pass.flight.departure_at).toLocaleString() : "—"}</strong></span></div>
    </div><div class="boarding-code"><small>Boarding code</small><strong class="tabular-nums">${escapeHtml(pass.boarding_code)}</strong></div>
    </article>`).join("") : '<div class="card empty-state"><strong>No boarding passes yet</strong>Once you book a flight, your pass will be saved here.</div>';
});
