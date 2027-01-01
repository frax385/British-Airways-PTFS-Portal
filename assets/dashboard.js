document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, money, showMessage, getSession, isEmployee } = window.BA;
  const session = await getSession();
  if (!session || !await isEmployee()) {
    showMessage(qs("#global-message"), "This page requires a signed-in employee role.", true);
    qs("#employee-stats").innerHTML = '<div class="card empty-state"><strong>Employee access required</strong>Sign in with an accepted staff role to view your dashboard.</div>';
    return;
  }
  const [{ data: user, error }, { data: effectiveRate, error: rateError }] = await Promise.all([
    db.from("users").select("robux_owed,total_robux_earned,total_flight_minutes,custom_robux_rate,ranks(display_name,hourly_robux_rate)").eq("id", session.user.id).single(),
    db.rpc("get_my_effective_robux_rate")
  ]);
  if (error || rateError) return showMessage(qs("#global-message"), (error || rateError).message, true);
  const { data: roles, error: roleError } = await db.from("user_roles").select("app_roles(display_name)").eq("user_id", session.user.id);
  if (roleError) return showMessage(qs("#global-message"), roleError.message, true);
  qs("#employee-rank").textContent = `Your synced employee information and shift activity. Roles: ${roles.map(role => role.app_roles.display_name).join(", ") || "Employee"}`;
  qs("#employee-stats").innerHTML = `
    <div class="stat"><span>Synced rank</span><strong>${escapeHtml(user.ranks?.display_name || "Unranked")}</strong><div class="stat-subline">Current Discord-linked rank</div></div>
    <div class="stat"><span>Total flight hours</span><strong class="numeric">${(Number(user.total_flight_minutes || 0) / 60).toFixed(1)}</strong><div class="stat-subline">Recorded crew time</div></div>
    <div class="stat"><span>Robux owed</span><strong class="numeric">${Number(user.robux_owed || 0).toLocaleString()}</strong><div class="stat-subline">Payroll balance</div></div>
    <div class="stat"><span>Active status</span><strong id="active-status" class="active-status-value">Off Duty</strong><div id="elapsed-time" class="elapsed-timer">No open shift</div></div>`;
  qs("#payroll-summary").innerHTML = `<span>Lifetime earned <strong class="numeric">${Number(user.total_robux_earned || 0).toLocaleString()} Robux</strong></span><span>Effective pay rate <strong class="numeric">${Number(effectiveRate || 0).toLocaleString()} Robux/hr</strong></span>`;
  const [flights, licenses] = await Promise.all([
    db.from("flights").select("id,flight_number,status").in("status", ["Scheduled","Boarding","Departing","In Air"]).order("departure_at"),
    db.from("aircraft_licenses").select("aircraft,granted_at").eq("user_id", session.user.id).order("aircraft")
  ]);
  if (flights.error || licenses.error) return showMessage(qs("#global-message"), (flights.error || licenses.error).message, true);
  qs("#shift-flight").innerHTML = flights.data.length ? flights.data.map(flight => `<option value="${flight.id}">${escapeHtml(flight.flight_number)} · ${escapeHtml(flight.status)}</option>`).join("") : '<option value="">No active flights available</option>';
  qs("#license-list").innerHTML = licenses.data.length ? licenses.data.map(item => `<li class="license-chip">${escapeHtml(item.aircraft)}</li>`).join("") : '<li class="muted">No aircraft licenses recorded.</li>';
  async function renderAssignedManifests() {
    const { data, error: manifestError } = await db.rpc("get_assigned_flight_manifest");
    if (manifestError) return showMessage(qs("#global-message"), manifestError.message, true);
    const flightsById = new Map();
    for (const row of data) {
      if (!flightsById.has(row.flight_id)) flightsById.set(row.flight_id, { flightNumber: row.flight_number, status: row.flight_status, passengers: [] });
      if (row.booking_id) flightsById.get(row.flight_id).passengers.push(row);
    }
    qs("#assigned-manifests").innerHTML = flightsById.size ? [...flightsById.values()].map(flight => `<article class="card stack">
      <div class="card-heading"><div><p class="eyebrow">Passenger manifest</p><h2>${escapeHtml(flight.flightNumber)}</h2></div><span class="status-pill status-${flight.status.toLowerCase().replaceAll(" ","-")}">${escapeHtml(flight.status)}</span></div>
      ${flight.passengers.length ? `<div class="manifest-passenger-list">${flight.passengers.map(passenger => {
        const orders = passenger.menu_orders || [];
        const service = orders.length ? orders.map(order => {
          const choices = Object.entries(order.items || {}).flatMap(([category,items]) => items.map(item => `${category}: ${item}`)).join(" · ");
          return `<div class="manifest-order"><strong>${order.order_kind === "complimentary_snack" ? "Complimentary snack" : `Meal service ${order.order_number}`}</strong><span>${escapeHtml(choices)} · ${money(order.total_price)}</span></div>`;
        }).join("") : '<span class="muted">No menu orders</span>';
        return `<div class="manifest-passenger"><div class="manifest-passenger-heading"><strong>${escapeHtml(passenger.passenger_name)}</strong><span>${passenger.priority_boarding ? '<span class="status-pill status-open">Priority Boarding</span> · ' : ""}${escapeHtml(passenger.seat_number)} · ${escapeHtml(passenger.ticket_class)} · Pass ${escapeHtml(passenger.boarding_code)}</span></div><div class="manifest-orders">${service}</div></div>`;
      }).join("")}</div>` : '<div class="empty-state">No passengers booked.</div>'}
    </article>`).join("") : '<div class="card empty-state">No active flights are assigned to you.</div>';
  }
  let activeTimer;
  function updateActiveStatus(openShift) {
    const status = qs("#active-status");
    const timer = qs("#elapsed-time");
    if (!status || !timer) return;
    if (activeTimer) clearInterval(activeTimer);
    if (!openShift) {
      status.textContent = "Off Duty";
      timer.textContent = "No open shift";
      return;
    }
    status.innerHTML = '<span class="live-dot pulse" aria-hidden="true"></span>Clocked In';
    const renderElapsed = () => {
      const elapsedSeconds = Math.max(0, Math.floor((Date.now() - new Date(openShift.clocked_in_at).getTime()) / 1000));
      const hours = String(Math.floor(elapsedSeconds / 3600)).padStart(2, "0");
      const minutes = String(Math.floor(elapsedSeconds % 3600 / 60)).padStart(2, "0");
      const seconds = String(elapsedSeconds % 60).padStart(2, "0");
      timer.textContent = `Elapsed ${hours}:${minutes}:${seconds}`;
    };
    renderElapsed();
    activeTimer = setInterval(renderElapsed, 1000);
  }
  async function refreshShifts() {
    const { data, error: shiftError } = await db.from("clock_sessions").select("id,flight_id,clocked_in_at,clocked_out_at,minutes_worked,robux_earned,flights(flight_number)").eq("user_id", session.user.id).order("clocked_in_at", { ascending: false }).limit(30);
    if (shiftError) return showMessage(qs("#shift-message"), shiftError.message, true);
    updateActiveStatus(data.find(item => !item.clocked_out_at));
    qs("#shift-list").innerHTML = data.length ? data.map(item => `<tr><td>${escapeHtml(item.flights?.flight_number || "Shift")}</td><td><time class="tabular-nums" datetime="${escapeHtml(item.clocked_in_at)}">${new Date(item.clocked_in_at).toLocaleString()}</time></td><td>${item.clocked_out_at ? `<time class="tabular-nums" datetime="${escapeHtml(item.clocked_out_at)}">${new Date(item.clocked_out_at).toLocaleString()}</time>` : '<span class="pill status-open">Open</span>'}</td><td class="numeric">${item.minutes_worked ?? "—"}</td><td class="numeric">${item.robux_earned ?? "—"}</td></tr>`).join("") : '<tr><td colspan="5"><div class="empty-state">No shifts have been recorded yet.</div></td></tr>';
  }
  qs("#clock-in").addEventListener("click", async () => {
    const flightId = qs("#shift-flight").value;
    const { error: actionError } = await db.rpc("clock_in", { target_flight: flightId });
    showMessage(qs("#shift-message"), actionError ? actionError.message : "Clocked in.", Boolean(actionError));
    await refreshShifts();
  });
  qs("#clock-out").addEventListener("click", async () => {
    const { error: actionError } = await db.rpc("clock_out");
    showMessage(qs("#shift-message"), actionError ? actionError.message : "Clocked out and payroll recorded.", Boolean(actionError));
    await Promise.all([refreshShifts(), renderAssignedManifests()]);
  });
  await refreshShifts();
});
