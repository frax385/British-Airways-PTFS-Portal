document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession } = window.BA;
  const demoMode = new URLSearchParams(window.location.search).get("demo") === "1"
    && ["localhost", "127.0.0.1", "::1"].includes(window.location.hostname);
  if (demoMode) {
    showMessage(qs("#global-message"), "Read-only demo preview. This sample boarding pass is not a real booking and nothing is saved.");
    qs("#roblox").value = "AlexMorganPTFS";
    qs("#roblox").disabled = true;
    qs("#profile-form button").disabled = true;
    qs("#sync-roles").disabled = true;
    qs("#profile-message").textContent = "Sample account · role sync disabled in demo.";
    qs("#miles-summary").innerHTML = '<strong class="tabular-nums">125 BA Miles</strong><span>25 miles per completed attended flight</span>';
    qs("#passenger-badges").innerHTML = '<span class="passenger-badge"><strong>First Flight</strong><small>Common · earned 30 Dec 2026</small></span><span class="passenger-badge"><strong>Frequent Traveller</strong><small>Uncommon · earned 30 Dec 2026</small></span>';
    qs("#passes").innerHTML = `<article class="card boarding-pass interactive-card">
      <div class="boarding-pass-main"><div class="boarding-pass-header"><div><p class="eyebrow">BA204</p><h2>EGLL <span aria-hidden="true">→</span> KJFK</h2></div>
        <span class="status-pill status-open">Booked</span></div>
        <span class="status-pill status-open">Priority Boarding · Executive Club</span>
        <div class="boarding-pass-details"><span><small>Passenger</small><strong>AlexMorganPTFS</strong></span><span><small>Cabin</small><strong>Business</strong></span><span><small>Seat</small><strong class="tabular-nums">14A</strong></span><span><small>Departure</small><strong class="tabular-nums">2 Jan 2027, 18:30</strong></span></div>
      </div><div class="boarding-code"><small>Boarding code</small><strong class="tabular-nums">A7F2C91B</strong></div>
        <a class="button" href="../menu/?demo=1">Preview in-flight menu</a>
      <button class="button" disabled>Cancel booking · 25% refund</button>
    </article>`;
    return;
  }
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Login with Discord to view your profile.", true);
    qs("#miles-summary").textContent = "Sign in to view your BA Miles balance.";
    qs("#passenger-badges").innerHTML = '<p class="muted">Sign in to view your earned badges.</p>';
    qs("#passes").innerHTML = '<div class="card empty-state"><strong>Sign in to view your passes</strong>Your profile and boarding passes are available after Discord login.</div>';
    return;
  }
  const [userResult, milesResult, badgesResult, settingsResult] = await Promise.all([
    db.from("users").select("roblox_username").eq("id", session.user.id).single(),
    db.from("passenger_miles_balances").select("balance").eq("user_id", session.user.id).maybeSingle(),
    db.from("passenger_badges").select("badge_key,source,earned_at").eq("user_id", session.user.id).order("earned_at"),
    db.from("system_settings").select("setting_key,setting_value").in("setting_key", ["passenger_miles_per_flight","passenger_miles_badges"])
  ]);
  const rewardsError = [userResult,milesResult,badgesResult,settingsResult].find(result => result.error);
  if (rewardsError) return showMessage(qs("#global-message"), rewardsError.error.message, true);
  const user = userResult.data;
  const rewardSettings = Object.fromEntries(settingsResult.data.map(item => [item.setting_key,item.setting_value]));
  const badgeDefinitions = Object.fromEntries((rewardSettings.passenger_miles_badges || []).map(badge => [badge.key,badge]));
  qs("#miles-summary").innerHTML = `<strong class="tabular-nums">${Number(milesResult.data?.balance || 0).toLocaleString("en-GB")} BA Miles</strong><span>Earn ${Number(rewardSettings.passenger_miles_per_flight || 25)} miles for each host-confirmed completed flight. <a href="../store/">Visit the BA Miles Shop</a></span>`;
  qs("#passenger-badges").innerHTML = badgesResult.data.length ? badgesResult.data.map(earned => {
    const definition = badgeDefinitions[earned.badge_key] || { name: earned.badge_key, description: "" };
    return `<article class="passenger-badge"><strong>${escapeHtml(definition.name)}</strong><small>${escapeHtml(definition.rarity || "Badge")} · earned ${new Date(earned.earned_at).toLocaleDateString()}</small>${definition.description ? `<span>${escapeHtml(definition.description)}</span>` : ""}</article>`;
  }).join("") : '<p class="muted">No badges yet. Complete attended flights to earn your first one.</p>';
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
    .select("id,priority_boarding,flight:flights(flight_number,origin,destination,departure_at,status),ticket_class,seat_number,boarding_code,status,booked_at")
    .eq("user_id", session.user.id).order("booked_at", { ascending: false });
  if (passError) return showMessage(qs("#global-message"), passError.message, true);
  qs("#passes").innerHTML = passes.length ? passes.map(pass => `<article class="card boarding-pass interactive-card">
    <div class="boarding-pass-main"><div class="boarding-pass-header"><div><p class="eyebrow">${escapeHtml(pass.flight?.flight_number || "Flight")}</p><h2>${escapeHtml(pass.flight?.origin || "")} <span aria-hidden="true">→</span> ${escapeHtml(pass.flight?.destination || "")}</h2></div>
      <span class="status-pill status-${pass.status.toLowerCase()}">${escapeHtml(pass.status)}</span></div>
      ${pass.priority_boarding ? '<span class="status-pill status-open">Priority Boarding · Executive Club</span>' : ""}
      <div class="boarding-pass-details"><span><small>Passenger</small><strong>${escapeHtml(user.roblox_username || "Add username")}</strong></span><span><small>Cabin</small><strong>${escapeHtml(pass.ticket_class)}</strong></span><span><small>Seat</small><strong class="tabular-nums">${escapeHtml(pass.seat_number)}</strong></span><span><small>Departure</small><strong class="tabular-nums">${pass.flight?.departure_at ? new Date(pass.flight.departure_at).toLocaleString() : "—"}</strong></span></div>
    </div><div class="boarding-code"><small>Boarding code</small><strong class="tabular-nums">${escapeHtml(pass.boarding_code)}</strong></div>
    ${pass.status === "Booked" && pass.flight?.status === "In Air" ? `<a class="button" href="../menu/?booking_id=${encodeURIComponent(pass.id)}">View menu &amp; order</a>` : ""}
    ${pass.status === "Booked" ? '<button class="button" data-cancel-booking="' + escapeHtml(pass.id) + '">Cancel booking · 25% refund</button>' : ""}
    </article>`).join("") : '<div class="card empty-state"><strong>No boarding passes yet</strong>Once you book a flight, your pass will be saved here.</div>';
  qs("#passes").querySelectorAll("[data-cancel-booking]").forEach(button => button.addEventListener("click", async () => {
    if (!window.confirm("Cancel this booking? Before departure, you will receive a 25% ticket-price refund to your wallet.")) return;
    button.disabled = true;
    const { data, error: cancelError } = await db.rpc("cancel_booking", { target_booking: button.dataset.cancelBooking });
    if (cancelError) {
      button.disabled = false;
      return showMessage(qs("#global-message"), cancelError.message, true);
    }
    showMessage(qs("#global-message"), `Booking canceled. ${window.BA.money(data)} was refunded to your wallet.`);
    window.location.reload();
  }));
});
