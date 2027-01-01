document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession, hasTier, QUESTIONS, SHARED_APPLICATION_REQUIREMENTS } = window.BA;
  const aircraftLicenseOptions = [
    "A-350 License",
    "A-320 License",
    "A-380 License",
    "B-747 License",
    "B-787 License",
    "B-777 License",
    "ATR-72 License",
    "DHC-6 License",
    "Concorde License"
  ];
  const aircraftNamesByLicense = {
    "A-350 License": "Airbus A350",
    "A-320 License": "Airbus A320",
    "A-380 License": "Airbus A380",
    "B-747 License": "Boeing 747",
    "B-787 License": "Boeing 787",
    "B-777 License": "Boeing 777",
    "ATR-72 License": "ATR 72",
    "DHC-6 License": "DHC-6 Twin Otter",
    "Concorde License": "Concorde"
  };
  const flightRouteGroups = [
    {
      prefix: "WE",
      name: "West Express 🟣",
      routes: [
        ["GR", "Phapos", "R001"], ["Phapos", "GR", "R002"],
        ["GR", "Larnaca", "R003"], ["Larnaca", "GR", "R004"],
        ["GR", "Sauthemptona", "R005"], ["Sauthemptona", "GR", "R006"],
        ["Sauthemptona", "Phapos", "R007"], ["Phapos", "Sauthemptona", "R008"],
        ["Sauthemptona", "Larnaca", "R009"], ["Larnaca", "Sauthemptona", "R010"],
        ["Sauthemptona", "Tokyo Int.", "R011"], ["Tokyo Int.", "Sauthemptona", "R012"],
        ["Grindavik", "Tokyo Int.", "R013"], ["Tokyo Int.", "Grindavik", "R014"],
        ["GR", "Tokyo Int.", "R015"], ["Tokyo Int.", "GR", "R016"],
        ["Tokyo Int.", "Larnaca", "R017"], ["Larnaca", "Tokyo Int.", "R018"],
        ["Tokyo Int.", "Phapos", "R019"], ["Phapos", "Tokyo Int.", "R020"]
      ]
    },
    {
      prefix: "ET",
      name: "East Traverse 🔴",
      routes: [
        ["Phapos", "Izolirani", "R001"], ["Izolirani", "Phapos", "R002"],
        ["Larnaca", "Izolirani", "R003"], ["Izolirani", "Larnaca", "R004"],
        ["Perth Int.", "Izolirani", "R005"], ["Izolirani", "Perth Int.", "R006"],
        ["Perth Int.", "Phapos", "R007"], ["Phapos", "Perth Int.", "R008"],
        ["Perth Int.", "Larnaca", "R009"], ["Larnaca", "Perth Int.", "R010"],
        ["Perth Int.", "Tokyo Int.", "R011"], ["Tokyo Int.", "Perth Int.", "R012"],
        ["Izolirani", "Tokyo Int.", "R013"], ["Tokyo Int.", "Izolirani", "R014"],
        ["Tokyo Int.", "Phapos", "R015"], ["Phapos", "Tokyo Int.", "R016"],
        ["Larnaca", "Tokyo", "R017"], ["Tokyo", "Larnaca", "R018"]
      ]
    },
    {
      prefix: "CC",
      name: "Central Connector 🟢",
      routes: [
        ["GR", "Grindavik", "R001"], ["Grindavik", "GR", "R002"],
        ["GR", "Perth Int.", "R002"], ["Perth Int.", "GR", "R003"],
        ["GR", "Tokyo Int.", "R004"], ["Tokyo Int.", "GR", "R005"]
      ]
    },
    {
      prefix: "SL",
      name: "SeaLine 🔵",
      routes: [
        ["GR", "Izolirani", "R001"], ["Izolirani", "GR", "R002"],
        ["Izolirani", "Perth Int.", "R003"], ["Perth Int.", "Izolirani", "R004"],
        ["GR", "Perth Int.", "R005"], ["Perth Int.", "GR", "R006"]
      ]
    }
  ];
  let nextRouteId = 0;
  const flightRoutes = flightRouteGroups.flatMap(group => group.routes.map(([origin, destination, routeNumber]) => ({
    id: String(nextRouteId++),
    group: group.prefix,
    origin,
    destination,
    routeCode: `${group.prefix}-${routeNumber}`
  })));
  const routePresetOptions = flightRouteGroups.map(group => `
    <optgroup label="${escapeHtml(group.name)}">${flightRoutes.filter(route => route.group === group.prefix)
      .map(route => `<option value="${route.id}">${escapeHtml(route.routeCode)} · ${escapeHtml(route.origin)} → ${escapeHtml(route.destination)}</option>`)
      .join("")}</optgroup>
  `).join("");
  const airportOptions = [...new Set(flightRoutes.flatMap(route => [route.origin, route.destination]))]
    .map(airport => `<option value="${escapeHtml(airport)}">${escapeHtml(airport)}</option>`)
    .join("");
  const renderAircraftLicenseOptions = () => aircraftLicenseOptions
    .map(license => `<option value="${escapeHtml(license)}">${escapeHtml(license)}</option>`)
    .join("");
  function localDateTimeToUtcIso(dateValue, timeValue, timeZone) {
    const dateMatch = dateValue.match(/^(\d{4})-(\d{2})-(\d{2})$/);
    const timeMatch = timeValue.match(/^(\d{2}):(\d{2})$/);
    if (!dateMatch || !timeMatch) throw new Error("Enter a valid departure date and time.");
    const wanted = {
      year: Number(dateMatch[1]),
      month: Number(dateMatch[2]),
      day: Number(dateMatch[3]),
      hour: Number(timeMatch[1]),
      minute: Number(timeMatch[2])
    };
    const wantedAsUtc = Date.UTC(wanted.year, wanted.month - 1, wanted.day, wanted.hour, wanted.minute);
    const formatter = new Intl.DateTimeFormat("en-GB", {
      timeZone,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23"
    });
    const getWallClock = timestamp => {
      const parts = Object.fromEntries(formatter.formatToParts(new Date(timestamp)).map(part => [part.type, part.value]));
      return {
        year: Number(parts.year),
        month: Number(parts.month),
        day: Number(parts.day),
        hour: Number(parts.hour),
        minute: Number(parts.minute)
      };
    };
    let timestamp = wantedAsUtc;
    for (let attempt = 0; attempt < 4; attempt += 1) {
      const actual = getWallClock(timestamp);
      const actualAsUtc = Date.UTC(actual.year, actual.month - 1, actual.day, actual.hour, actual.minute);
      const difference = wantedAsUtc - actualAsUtc;
      if (difference === 0) break;
      timestamp += difference;
    }
    const resolved = getWallClock(timestamp);
    if (Object.keys(wanted).some(key => resolved[key] !== wanted[key])) {
      throw new Error("That Central European time does not exist because of the daylight-saving clock change. Choose another time.");
    }
    return new Date(timestamp).toISOString();
  }
  const demoMode = new URLSearchParams(window.location.search).get("demo") === "1"
    && ["localhost", "127.0.0.1", "::1"].includes(window.location.hostname);
  if (demoMode) {
    const output = qs("#staff-content");
    const demoTabs = [
      { key: "flights", label: "Flight Hosts" },
      { key: "applications", label: "HR & Applications" },
      { key: "employees", label: "Employee Management" },
      { key: "settings", label: "Full Admin" }
    ];
    showMessage(qs("#global-message"), "Read-only demo preview. This is sample data; nothing is connected or saved.");
    qs("#tier-label").textContent = "Local preview · all four staff tiers";
    qs("#staff-tabs").innerHTML = demoTabs.map((tab, index) =>
      `<button class="button${index === 0 ? " active" : ""}" data-demo-tab="${tab.key}">${tab.label}</button>`
    ).join("");

    function renderDemo(tab) {
      qs("#staff-tabs").querySelectorAll("[data-demo-tab]").forEach(button =>
        button.classList.toggle("active", button.dataset.demoTab === tab)
      );
      qs("#staff-message").textContent = "";
      if (tab === "flights") {
        output.innerHTML = `<article class="card stack"><div><p class="eyebrow">Flight operations</p><h2>Schedule a flight</h2><p class="muted">Choose named employees for each department. At least one aircraft-licensed pilot is required; other roles are optional.</p></div>
          <div class="form-grid"><div class="field"><label>Flight number</label><input value="BA204" disabled></div><div class="field"><label>Route code</label><input value="BA204" disabled></div>
          <div class="field"><label>Plane / aircraft</label><input value="Boeing 787-9" disabled></div><div class="field"><label>Required aircraft license</label><input value="Boeing 787" disabled></div>
          <div class="field"><label>From / origin</label><input value="EGLL" disabled></div><div class="field"><label>To / destination</label><input value="KJFK" disabled></div>
          <div class="field"><label>Departure date / time</label><input value="30 Dec 2026 · 18:30" disabled></div><div class="field"><label>Plane arrival</label><input value="17:00" disabled></div>
          <div class="field"><label>Gate / boarding window</label><input value="Gate 12 · 17:30–18:15" disabled></div><div class="field"><label>Passenger capacity</label><input type="number" value="15" disabled></div></div>
          <h3>Assigned departments</h3><div class="crew-form-grid">
          <fieldset class="crew-role-fieldset"><legend>Pilots · required</legend><label class="crew-checkbox"><input type="checkbox" checked disabled><span>Alex Morgan · licensed</span></label></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Air Traffic Control</legend><label class="crew-checkbox"><input type="checkbox" checked disabled><span>Casey Brown</span></label></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Ground Operations</legend><label class="crew-checkbox"><input type="checkbox" checked disabled><span>Sam Taylor</span></label></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Cabin Crew</legend><label class="crew-checkbox"><input type="checkbox" checked disabled><span>Jordan Lee</span></label></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Escort Pilots</legend><p class="muted">Optional</p></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Coast Guard</legend><p class="muted">Optional</p></fieldset>
          <fieldset class="crew-role-fieldset"><legend>Airport Workers</legend><p class="muted">Optional</p></fieldset></div>
          <div class="field"><label>Flight hosting information</label><textarea disabled>Boarding closes in 3 hours. We need 3 more crew members.</textarea></div>
          <div class="flight-class-options"><strong>Cabins offered</strong><div class="class-toggle-grid"><label><input type="checkbox" checked disabled> Economy</label><label><input type="checkbox" checked disabled> Premium Economy</label><label><input type="checkbox" checked disabled> Business</label><label><input type="checkbox" checked disabled> First Class</label></div></div>
          <div class="field"><label>Reason</label><input value="Demo preview" disabled></div><button class="button primary" disabled>Create flight</button></article>
          <article class="card stack"><div><p class="eyebrow">Crew management</p><h2>Edit crew on a scheduled flight</h2><p class="muted">Update named department assignments later; changes sync to the website and Discord embed.</p></div><div class="field"><label>Flight</label><select disabled><option>BA204 · EGLL → KJFK</option></select></div><button class="button primary" disabled>Save crew assignments</button></article>
          <article class="card table-wrap"><h2>Scheduled flights</h2><table><thead><tr><th>Flight</th><th>Route / aircraft</th><th>Departure</th><th>Status</th><th>Passengers</th><th>Actions</th></tr></thead><tbody>
          <tr><td><strong>BA204</strong></td><td>EGLL → KJFK<br><small>Boeing 787-9</small></td><td class="tabular-nums">30 Dec 2026, 18:30</td><td><span class="status-pill status-in-air">In Air</span></td><td><button class="button" data-demo-manifest="BA204">Manifest · 4</button></td><td><button class="button" disabled>Edit crew</button> <button class="button" disabled>Update</button></td></tr>
          <tr><td><strong>BA118</strong></td><td>EGLL → OMDB<br><small>Airbus A380</small></td><td class="tabular-nums">30 Dec 2026, 20:15</td><td><span class="status-pill status-scheduled">Scheduled</span></td><td><button class="button" disabled>Manifest · 9</button></td><td><button class="button" disabled>Edit crew</button> <button class="button" disabled>Update</button></td></tr>
          <tr><td><strong>BA072</strong></td><td>EGLL → GLA<br><small>Airbus A320</small></td><td class="tabular-nums">30 Dec 2026, 16:00</td><td><span class="status-pill status-ended">Ended</span></td><td><button class="button" disabled>Manifest · 15</button></td><td><button class="button" disabled>Edit crew</button> <button class="button" disabled>Update</button></td></tr>
          </tbody></table></article><div id="demo-manifest-preview"></div>
          <article class="card stack"><div><p class="eyebrow">Approval queue · sample</p><h2>Post-flight £5,000 rewards</h2><p><strong>BA072 · EGLL → GLA</strong> · 3 eligible members · £15,000 total</p></div>
          <ul><li>Alex Morgan · assigned crew · £5,000</li><li>Jordan Lee · crew and booked passenger, counted once · £5,000</li><li>Riley Chen · booked passenger · £5,000</li></ul>
          <p class="muted">In the live portal, a Flight Host or higher reviews the list, enters a reason and approves. A recipient cannot approve their own reward batch.</p>
          <button class="button primary" disabled>Approve reward batch · demo only</button></article>
          <article class="card"><p class="eyebrow">Charter requests</p><h2>Private jet requests</h2><div class="shift-review-row"><span><strong>Diamond DA50</strong><small>Jordan Lee · 30 Dec 2026</small></span><button class="button" disabled>Claim</button></div></article>`;
      } else if (tab === "applications") {
        const demoAnswers = {
          disclaimer_agreed: true,
          age_13_plus: true,
          game_experience_4h: true,
          can_join_discord_vc: true,
          no_ai_generated_content: true,
          question_1: "I am an active aviation enthusiast who enjoys learning about aircraft, routes, and the teamwork that makes each flight run smoothly. I would like to join British Airways PTFS because I want to contribute reliably, improve my communication, and help create welcoming, organized flights for members. I have participated in virtual airline events before and understand that punctuality, respectful conduct, and following the host's instructions are essential.",
          question_2: 8,
          question_3: 820,
          question_4: "Yes",
          question_5: "Yes",
          question_6: "No, but I can buy it if needed.",
          question_7: "A pilot should prepare the aircraft, follow the flight host's instructions, listen to ATC, and communicate clearly at each stage of the flight. For example, I would request clearance, read back the assigned runway and route, report ready for taxi, and request takeoff clearance before departing. If ATC gives a new instruction, I would acknowledge it, follow it safely, and report when established or approaching the destination. I would stay calm, keep radio calls concise, and never ignore a hold or safety instruction."
        };
        output.innerHTML = `<article class="card application-settings"><div><p class="eyebrow">Hiring status</p><h2>Application availability</h2><p class="muted">Toggle each role independently.</p></div><div class="availability-grid">
          ${["Pilot","Air Traffic Control (ATC)","Ground Operations","Flight Attendant","Escort Pilot","Coast Guard","Boarding Agent"].map(role => `<label class="availability-row"><span>${escapeHtml(role)}</span><span class="availability-control"><span class="badge status-open">Open</span><input type="checkbox" checked disabled aria-label="${escapeHtml(role)} demo availability"></span></label>`).join("")}</div></article>
          <article class="card stack application-review-card"><div class="review-heading"><div><span class="status-pill status-pending">Pending</span><h2>Pilot</h2></div><div class="review-applicant"><strong>Jordan Lee</strong><small>30 Dec 2026, 12:05</small></div></div>
          ${renderApplicationAnswers(demoAnswers, "Pilot")}
          <div class="field"><label>Required reason / review note</label><input value="Demo preview" disabled></div><div class="table-actions"><button class="button primary" disabled>Accept</button><button class="button" disabled>Interview</button><button class="button danger" disabled>Deny</button></div></article>`;
      } else if (tab === "employees") {
        output.innerHTML = `<article class="card table-wrap"><h2>Employee roster & pay</h2><table><thead><tr><th>Employee</th><th>Rank</th><th>Custom Robux/hr</th><th>Owed</th><th>Action</th></tr></thead><tbody>
          <tr><td><strong>Alex Morgan</strong></td><td><select disabled><option>Senior Pilot</option></select></td><td><input class="compact-input numeric" value="65" disabled></td><td class="numeric"><strong>1,250</strong></td><td><button class="button" disabled>Save</button> <button class="button primary" disabled>Mark Paid</button></td></tr>
          <tr><td><strong>Jordan Lee</strong></td><td><select disabled><option>Flight Attendant</option></select></td><td><input class="compact-input numeric" placeholder="Rank default" disabled></td><td class="numeric"><strong>420</strong></td><td><button class="button" disabled>Save</button> <button class="button primary" disabled>Mark Paid</button></td></tr>
          </tbody></table></article>
          <article class="card"><p class="eyebrow">Fleet clearances</p><h2>Aircraft licenses</h2><div class="license-roster"><div class="license-roster-row"><span>Alex Morgan</span><span class="license-chip">Boeing 787</span><button class="button" disabled>Remove</button></div><div class="form-grid license-form"><select disabled><option>Choose employee</option></select><input placeholder="Aircraft name" disabled><input placeholder="Required reason" disabled><button class="button primary" disabled>Add license</button></div></div></article>
          <article class="card"><div class="card-heading"><div><p class="eyebrow">Safety review</p><h2>Open shifts</h2></div><span class="pill">1 open</span></div><div class="shift-review-row"><span><span class="badge status-urgent">Over safety cap</span><strong>Jordan Lee</strong><small>BA204 · Since 30 Dec 2026, 08:15</small></span><button class="button" disabled>Adjust times</button></div></article>
          <article class="card"><p class="eyebrow">Recent activity</p><h2>Shift history</h2><div class="shift-review-row"><span><strong>Alex Morgan</strong><small>BA118 · 29 Dec 2026 · 94 minutes · 102 Robux</small></span><button class="button" disabled>Edit times</button></div></article>`;
      } else {
        output.innerHTML = `<article class="card stack bot-health-card"><div class="card-heading"><div><p class="eyebrow">Live integration</p><h2>Discord bot & sync health</h2><p class="muted">Last heartbeat, queue backlog, and recent failures.</p></div><button class="button" disabled>Refresh</button></div><div class="bot-health-grid">
          <div class="detail-cell"><span class="detail-label">Bot status</span><span class="status-pill status-open">Online</span></div><div class="detail-cell"><span class="detail-label">Last heartbeat</span><span class="detail-value">Just now</span></div>
          <div class="detail-cell"><span class="detail-label">Role sync waiting / failed</span><span class="detail-value">0 / 0</span></div><div class="detail-cell"><span class="detail-label">Flight sync waiting / failed</span><span class="detail-value">0 / 0</span></div>
          <div class="detail-cell"><span class="detail-label">Last successful sync</span><span class="detail-value">30 Dec 2026, 19:28</span></div></div></article>
          <article class="card stack"><div><p class="eyebrow">Wallet controls</p><h2>Manual £ wallet adjustment</h2>
          <p class="muted">Positive amounts grant pounds; negative amounts deduct them. The balance cannot go below £0. A reason is required and the adjustment is audited.</p></div>
          <div class="form-grid"><div class="field"><label>Member</label><select disabled><option>Jordan Lee · £1,250</option></select></div>
          <div class="field"><label>Amount in whole pounds</label><input value="500" disabled></div><div class="field"><label>Reason</label><input value="Demo preview only" disabled></div></div>
          <button class="button primary" disabled>Apply adjustment · demo only</button></article>
          <div class="settings-grid">
          <article class="card setting-group"><div><p class="eyebrow">System variables</p><h2>Payroll & rank rates</h2></div><div class="field setting-field"><label>base_robux_rate<small>Default hourly payroll rate</small></label><textarea disabled>50</textarea></div><div class="field setting-field"><label>rank_rates<small>Hourly rates by rank</small></label><textarea disabled>{"Pilot": 60, "Senior Pilot": 75}</textarea></div></article>
          <article class="card setting-group"><div><p class="eyebrow">System variables</p><h2>Applications & employee safety</h2></div><div class="field setting-field"><label>reapply_cooldown_days<small>Cooldown after denial</small></label><textarea disabled>7</textarea></div><div class="field setting-field"><label>shift_safety_cap_hours<small>Flag open shifts for review</small></label><textarea disabled>3</textarea></div></article>
          <article class="card setting-group"><div><p class="eyebrow">System variables</p><h2>Store prices & expiry</h2></div><div class="field setting-field"><label>ticket_prices<small>Prices in server wallet pounds</small></label><textarea disabled>{"Economy": 250, "Business": 1500}</textarea></div></article>
          <article class="card setting-group"><div><p class="eyebrow">System variables</p><h2>Discord integration</h2></div><div class="field setting-field"><label>discord_role_ids<small>Role IDs mapped to portal ranks</small></label><textarea disabled>{"pilot": "000000000000000001"}</textarea></div></article>
          </div><article class="card setting-footer"><div class="field"><label>Reason for changes</label><input placeholder="Required audit note" disabled></div><button class="button primary" disabled>Save settings</button><button class="button" disabled>Resync Discord roles</button></article>
          <article class="card stack"><div><p class="eyebrow">Flight-host messaging</p><h2>Public flight information</h2><p class="muted">This text appears on a public flight detail card. Full Admin only.</p></div>
          <div class="flight-info-editor"><div class="flight-info-heading"><strong>BA204 · EGLL → KJFK</strong><small>Boarding · 30 Dec 2026, 18:30</small></div><div class="field"><label>Public flight-card information</label><textarea disabled>Boarding closes in 3 hours. We need 3 more crew members.</textarea></div>
          <div class="setting-footer"><div class="field"><label>Reason for this change</label><input value="Demo preview" disabled></div><button class="button primary" disabled>Save flight information</button></div></div></article>
          <article class="card table-wrap audit-card"><div class="audit-heading"><div><p class="eyebrow">Accountability</p><h2>Audit log</h2></div><input placeholder="Search all changes" disabled></div><table><thead><tr><th>Time</th><th>Actor</th><th>Target</th><th>Field</th><th>Before → after</th><th>Reason</th></tr></thead><tbody>
          <tr><td class="tabular-nums">30 Dec 2026, 11:42</td><td>Alex Morgan</td><td>Jordan Lee</td><td>custom_robux_rate</td><td><span class="audit-old">null</span><span class="audit-arrow">→</span><span class="audit-new">65</span></td><td>Promotion review</td></tr>
          <tr><td class="tabular-nums">30 Dec 2026, 10:18</td><td>System</td><td>BA204</td><td>status</td><td><span class="audit-old">Scheduled</span><span class="audit-arrow">→</span><span class="audit-new">Boarding</span></td><td>Flight host update</td></tr>
          </tbody></table></article>`;
      }
      if (tab === "flights") {
        output.querySelectorAll("[data-demo-manifest]").forEach(button => button.addEventListener("click", () => {
          const passengers = [
            { seat: "14A", name: "Alex Morgan", cabin: "Business", code: "A7F2C91B", priority: true, boarded: true, orders: ["Welcome drink: Champagne", "Drink: Lemonade", "Meal: Vegan curry with rice", "Snacks: Mixed nuts, Crackers · £40"] },
            { seat: "8C", name: "Jordan Lee", cabin: "Premium Economy", code: "B3C8D5A1", priority: true, boarded: true, orders: ["Service 1: Grilled chicken with herb rice, Orange juice · £17", "Complimentary snack: Mixed nuts · £0", "Service 2: Baked fish with vegetables, Hot chocolate · £17"] },
            { seat: "22B", name: "Casey Brown", cabin: "Economy", code: "C4D9E2F6", priority: false, boarded: false, orders: ["Meal: Chicken meal, Coffee, Crackers · £12"] },
            { seat: "2A", name: "Riley Chen", cabin: "First Class", code: "D8E1F7A3", priority: false, boarded: true, orders: ["Service: Champagne, Shrimp cocktail, Wagyu beef, Buttered asparagus, Chocolate lava cake · Included"] }
          ];
          const manifest = qs("#demo-manifest-preview");
          manifest.innerHTML = `<article class="card stack"><div class="card-heading"><div><p class="eyebrow">Passenger manifest · sample</p><h2>BA204 · EGLL → KJFK</h2></div><span class="status-pill status-in-air">In Air</span></div>
            <p class="muted">Sample only. Flight Hosts confirm boarded passengers here; eligible passengers earn BA Miles after the flight ends.</p>
            <div class="table-wrap"><table><thead><tr><th>Seat</th><th>Passenger</th><th>Cabin</th><th>Boarding code</th><th>Attendance</th><th>Meal orders</th></tr></thead><tbody>
              ${passengers.map(passenger => `<tr><td class="tabular-nums">${passenger.priority ? '<span class="status-pill status-open">Priority</span><br>' : ""}${escapeHtml(passenger.seat)}</td>
                <td>${escapeHtml(passenger.name)}</td><td>${escapeHtml(passenger.cabin)}</td><td class="tabular-nums">${escapeHtml(passenger.code)}</td>
                <td><span class="status-pill ${passenger.boarded ? "status-open" : "status-pending"}">${passenger.boarded ? "Boarded" : "Not confirmed"}</span><br><button class="button" disabled>Confirm boarded</button></td>
                <td>${passenger.orders.map(order => `<div class="manifest-order">${escapeHtml(order)}</div>`).join("")}</td></tr>`).join("")}
            </tbody></table></div></article>`;
          manifest.scrollIntoView({ behavior: "smooth", block: "start" });
        }));
      }
    }

    qs("#staff-tabs").addEventListener("click", event => {
      const button = event.target.closest("[data-demo-tab]");
      if (button) renderDemo(button.dataset.demoTab);
    });
    renderDemo("flights");
    return;
  }
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Sign in with Discord to open Staff Panel.", true);
    qs("#staff-content").innerHTML = '<div class="card empty-state"><strong>Staff access is protected</strong>Sign in with a staff role to see your tools.</div>';
    return;
  }
  const output = qs("#staff-content");
  const ownerResult = await db.rpc("current_user_is_portal_owner");
  if (ownerResult.error) {
    showMessage(qs("#global-message"), ownerResult.error.message, true);
    return;
  }
  const isOwner = ownerResult.data === true;
  async function renderOwnerPreview() {
    if (!isOwner) return;
    output.innerHTML = `<article class="card stack"><div><p class="eyebrow">Owner access</p><h2>Read-only member preview</h2><p class="muted">Preview a member's profile and Employee Hub. No actions are available in this view.</p></div>
      <div class="field"><label for="owner-preview-member">Member</label><select id="owner-preview-member"></select></div></article>
      <div id="owner-preview-content" class="stack" aria-live="polite"></div>`;
    const previewContent = qs("#owner-preview-content");
    const memberSelect = qs("#owner-preview-member");
    const { data: members, error: membersError } = await db.rpc("get_owner_preview_members");
    if (membersError) {
      previewContent.innerHTML = `<article class="card empty-state">${escapeHtml(membersError.message)}</article>`;
    } else if (!members.length) {
      previewContent.innerHTML = '<article class="card empty-state">No member accounts are available to preview.</article>';
    } else {
      memberSelect.innerHTML = members.map(member =>
        `<option value="${escapeHtml(member.member_id)}">${escapeHtml(member.display_name)}${member.employee_access ? " · Employee" : ""}</option>`
      ).join("");
      const renderPreview = async () => {
        previewContent.innerHTML = '<div class="skeleton-card"></div><div class="skeleton-card"></div>';
        const { data: view, error: previewError } = await db.rpc("get_owner_member_preview", {
          target_user: memberSelect.value
        });
        if (previewError) {
          previewContent.innerHTML = `<article class="card empty-state">${escapeHtml(previewError.message)}</article>`;
          return;
        }
        const profile = view.profile || {};
        const employee = view.employee || {};
        const membership = view.membership;
        const formatHours = minutes => `${(Number(minutes || 0) / 60).toFixed(1)} hours`;
        const field = (label, value) => `<div class="detail-cell"><span class="detail-label">${escapeHtml(label)}</span><span class="detail-value">${escapeHtml(String(value ?? "—"))}</span></div>`;
        const list = (items, renderItem, emptyText) => Array.isArray(items) && items.length
          ? items.map(renderItem).join("")
          : `<p class="muted">${escapeHtml(emptyText)}</p>`;
        const formatOrderItems = items => Array.isArray(items)
          ? items.map(item => typeof item === "string" ? item : item.name || JSON.stringify(item)).join(", ")
          : JSON.stringify(items || {});
        const badgeNames = Object.fromEntries((view.miles?.badge_catalog || []).map(badge => [badge.key, badge.name]));
        const roles = list(view.roles, role =>
          `<span class="license-chip">${escapeHtml(role.name)}${role.staff_tier ? ` · Tier ${Number(role.staff_tier)}` : ""}</span>`, "No synced portal roles.");
        const tickets = list(view.inventory?.tickets, item =>
          `<div class="shift-review-row"><span><strong>${escapeHtml(item.name)}</strong><small>${escapeHtml(item.kind)} · ${item.used_at ? "Used" : item.expires_at ? `Expires ${new Date(item.expires_at).toLocaleString()}` : "No expiry"}</small></span></div>`, "No tickets in inventory.");
        const badges = list(view.miles?.badges, badge =>
          `<span class="license-chip">${escapeHtml(badgeNames[badge.key] || badge.key)} · ${new Date(badge.earned_at).toLocaleDateString()}</span>`, "No profile badges earned.");
        const passes = list(view.passes, pass =>
          `<div class="shift-review-row"><span><strong>${escapeHtml(pass.flight_number)} · ${escapeHtml(pass.origin)} → ${escapeHtml(pass.destination)}</strong><small>${escapeHtml(pass.ticket_class)} · Seat ${escapeHtml(pass.seat_number || "—")} · ${escapeHtml(pass.status)} · Code ${escapeHtml(pass.boarding_code || "—")}</small></span></div>`, "No boarding passes.");
        const licenses = list(employee.licenses, license => `<span class="license-chip">${escapeHtml(license)}</span>`, "No aircraft licenses.");
        const shifts = list(employee.shifts, shift =>
          `<div class="shift-review-row"><span><strong>${escapeHtml(shift.flight_number || "Shift")}</strong><small>${new Date(shift.clocked_in_at).toLocaleString()} → ${shift.clocked_out_at ? new Date(shift.clocked_out_at).toLocaleString() : "Open"} · ${Number(shift.minutes_worked || 0)} minutes · ${Number(shift.robux_earned || 0).toLocaleString()} Robux</small></span></div>`, "No shift history.");
        const manifests = list(employee.manifests, manifest =>
          `<article class="card"><h3>${escapeHtml(manifest.flight_number)} · ${escapeHtml(manifest.status)}</h3>${list(manifest.passengers, passenger =>
            `<div class="shift-review-row"><span><strong>${escapeHtml(passenger.passenger_name)} · ${escapeHtml(passenger.ticket_class)}</strong><small>Seat ${escapeHtml(passenger.seat_number || "—")} · ${escapeHtml(passenger.boarding_code || "—")}</small>${list(passenger.menu_orders, order =>
              `<small>${escapeHtml(order.order_kind)} ${Number(order.order_number)}: ${escapeHtml(formatOrderItems(order.items))} · £${Number(order.total_price || 0).toLocaleString("en-GB")}</small>`, "No meal selections.")}</span></div>`, "No booked passengers.")}</article>`, "No active hosted or assigned flights.");
        previewContent.innerHTML = `<div class="preview-readonly-banner"><strong>Read-only preview</strong><span>Actions are not available here. Data is fetched through an owner-guarded Supabase RPC.</span></div>
          <article class="card stack"><div class="preview-profile-heading">${profile.discord_avatar_url ? `<img class="preview-avatar" src="${escapeHtml(profile.discord_avatar_url)}" alt="">` : ""}<div><p class="eyebrow">Member profile</p><h2>${escapeHtml(profile.roblox_username || profile.discord_display_name || "Member")}</h2></div></div>
            <div class="flight-detail-grid">${field("Roblox username", profile.roblox_username)}${field("Discord display name", profile.discord_display_name)}${field("Synced rank", profile.rank_name)}${field("Total flight time", formatHours(profile.total_flight_minutes))}${field("Wallet balance", `£${Number(profile.wallet_balance || 0).toLocaleString("en-GB")}`)}${field("BA Miles", Number(view.miles?.balance || 0).toLocaleString("en-GB"))}${field("Membership", membership ? `${membership.tier} · expires ${new Date(membership.expires_at).toLocaleDateString()}` : "None")}${field("Robux owed", Number(profile.robux_owed || 0).toLocaleString("en-GB"))}${field("Total Robux earned", Number(profile.total_robux_earned || 0).toLocaleString("en-GB"))}</div>
            <div><h3>Portal roles</h3><div class="license-roster">${roles}</div></div>
            <div><h3>Profile badges</h3><div class="license-roster">${badges}</div></div>
            <div><h3>Boarding passes</h3><div class="license-roster">${passes}</div></div>
            <div><h3>Ticket inventory</h3><div class="license-roster">${tickets}</div></div>
            <div><h3>Class unlocks</h3><div class="license-roster">${list(view.inventory?.class_unlocks, value => `<span class="license-chip">${escapeHtml(value)}</span>`, "No class unlocks.")}</div></div>
          </article>
          <article class="card stack"><div><p class="eyebrow">Employee Hub</p><h2>${employee.available ? "Employee access active" : "No accepted employee role"}</h2><p class="muted">Preview only · clock, pay, and profile actions are disabled.</p></div>
            <div class="flight-detail-grid">${field("Synced rank", employee.rank_name)}${field("Flight hours", formatHours(employee.total_flight_minutes))}${field("Robux owed", Number(employee.robux_owed || 0).toLocaleString("en-GB"))}${field("Total Robux earned", Number(employee.total_robux_earned || 0).toLocaleString("en-GB"))}${field("Effective Robux / hour", `${Number(employee.effective_robux_rate || 0).toLocaleString("en-GB")} Robux`)}</div>
            <div><h3>Aircraft licenses</h3><div class="license-roster">${licenses}</div></div>
            <div><h3>Clock-in history</h3><div class="license-roster">${shifts}</div></div>
            <div><h3>Hosted / assigned flight manifests</h3><div class="stack">${manifests}</div></div>
          </article>`;
      };
      memberSelect.addEventListener("change", renderPreview);
      await renderPreview();
    }
  }
  let tier = 0;
  for (let check = 4; check >= 1; check--) if (await hasTier(check)) { tier = check; break; }
  if (!tier && !isOwner) {
    showMessage(qs("#global-message"), "Staff role required.", true);
    output.innerHTML = '<div class="card empty-state"><strong>No staff tools available</strong>Your current account does not hold a staff tier.</div>';
    return;
  }
  qs("#tier-label").textContent = tier
    ? `Access tier ${tier} · actions are checked again by Supabase`
    : "Owner-only, read-only member preview";
  const tabs = [
    { key: "flights", label: "Flight Hosts", tier: 1 },
    { key: "applications", label: "HR & Applications", tier: 2 },
    { key: "employees", label: "Employee Management", tier: 3 },
    { key: "settings", label: "Full Admin", tier: 4 },
    { key: "staff-access", label: "Staff Access", tier: 4 }
  ].filter(tab => tier >= tab.tier);
  if (isOwner) tabs.push({ key: "owner-preview", label: "Owner Preview" });
  qs("#staff-tabs").innerHTML = tabs.map((tab, index) => `<button class="button${index === 0 ? " active" : ""}" data-tab="${tab.key}">${tab.label}</button>`).join("");
  qs("#staff-tabs").addEventListener("click", event => {
    const button = event.target.closest("[data-tab]");
    if (button) render(button.dataset.tab);
  });
  const fail = error => showMessage(qs("#staff-message"), error.message, true);
  const success = text => showMessage(qs("#staff-message"), text);
  const reasonInput = `<div class="field"><label>Required reason / review note</label><input data-reason required></div>`;
  function renderApplicationAnswers(answers, role) {
    const data = answers && typeof answers === "object" ? answers : {};
    const shared = SHARED_APPLICATION_REQUIREMENTS.map(item => {
      const answer = Object.prototype.hasOwnProperty.call(data, item.key)
        ? data[item.key] === true ? "Agreed" : "Not agreed"
        : "Not recorded";
      return `<article class="application-answer-card"><span class="answer-label">Shared requirement</span><h3>${escapeHtml(item.label)}</h3><p class="application-answer-value">${escapeHtml(answer)}</p></article>`;
    }).join("");
    const questions = (QUESTIONS[role] || []).map((item, index) => {
      const answer = data[`question_${index + 1}`];
      let value = "No response recorded";
      if (answer !== undefined && answer !== null && answer !== "") {
        if (item.type === "number" && Number.isFinite(Number(answer))) value = `${Number(answer).toLocaleString()} minutes`;
        else if (item.type === "scale" && Number.isFinite(Number(answer))) value = `${Number(answer)} / 10`;
        else if (typeof answer === "object") value = JSON.stringify(answer, null, 2);
        else value = String(answer);
      }
      return `<article class="application-answer-card"><span class="answer-label">Question ${index + 1}</span><h3>${escapeHtml(item.question)}</h3><p class="application-answer-value">${escapeHtml(value)}</p></article>`;
    }).join("");
    return `<section class="application-answer-section"><h3>Application responses</h3><div class="application-answer-grid">${shared}${questions}</div></section>`;
  }

  async function render(tab) {
    qs("#staff-tabs").querySelectorAll("button").forEach(button => button.classList.toggle("active", button.dataset.tab === tab));
    qs("#staff-message").textContent = "";
    if (tab === "owner-preview") return renderOwnerPreview();
    if (tab === "flights") return renderFlights();
    if (tab === "applications") return renderApplications();
    if (tab === "employees") return renderEmployees();
    if (tab === "settings") return renderSettings();
    if (tab === "staff-access") return renderStaffAccess();
  }
  async function renderFlights() {
    const flightClasses = ["Economy", "Premium Economy", "Business", "First Class"];
    const [flightResult, jetResult, directoryResult, rewardsResult] = await Promise.all([
      db.from("flights").select("id,flight_number,route_code,origin,destination,aircraft,aircraft_arrival_time,required_license,departure_at,flight_date,display_time,gate,boarding_begins,boarding_ends,status,passenger_capacity,class_availability").order("departure_at", { ascending: false }).limit(50),
      db.rpc("get_jet_request_queue"),
      db.rpc("get_staff_directory"),
      db.from("flight_wallet_rewards").select("id,flight_id,user_id,recipient_name,amount,flights(flight_number,origin,destination)").eq("status","pending").order("created_at")
    ]);
    const error = flightResult.error || jetResult.error || directoryResult.error || rewardsResult.error;
    if (error) return fail(error);
    const flights = flightResult.data;
    const assignmentResult = flights.length
      ? await db.from("flight_assignments").select("flight_id,user_id,department_key,assignment_order").in("flight_id", flights.map(flight => flight.id))
      : { data: [], error: null };
    if (assignmentResult.error) return fail(assignmentResult.error);
    const assignments = assignmentResult.data || [];
    const directory = Object.fromEntries(directoryResult.data.map(person=>[person.user_id,person]));
    const rewardBatches = new Map();
    for (const reward of rewardsResult.data || []) {
      if (!rewardBatches.has(reward.flight_id)) rewardBatches.set(reward.flight_id, { flight: reward.flights, recipients: [] });
      rewardBatches.get(reward.flight_id).recipients.push(reward);
    }
    const rewardMarkup = rewardBatches.size
      ? [...rewardBatches.entries()].map(([flightId,batch]) => {
        const total = batch.recipients.reduce((sum,reward) => sum + Number(reward.amount),0);
        const isRecipient = batch.recipients.some(reward => reward.user_id === session.user.id);
        const flightName = batch.flight
          ? `${batch.flight.flight_number} · ${batch.flight.origin} → ${batch.flight.destination}`
          : "Completed flight";
        return `<article class="card stack"><div><p class="eyebrow">Post-flight wallet rewards</p><h3>${escapeHtml(flightName)}</h3>
          <p>${batch.recipients.length} eligible member(s) · £5,000 each · £${total.toLocaleString("en-GB")} total</p></div>
          <ul>${batch.recipients.map(reward => `<li>${escapeHtml(reward.recipient_name)} · £${Number(reward.amount).toLocaleString("en-GB")}</li>`).join("")}</ul>
          <button class="button primary" data-approve-wallet-rewards="${escapeHtml(flightId)}" ${isRecipient ? "disabled" : ""}>Approve reward batch</button>
          ${isRecipient ? '<p class="muted">Another Flight Host or higher must approve because you are eligible for this reward.</p>' : ""}</article>`;
      }).join("")
      : '<article class="card empty-state"><strong>No rewards awaiting approval</strong>When an ended flight has eligible crew or booked passengers, its reward batch will appear here.</article>';
    const crewRoles = [
      { key: "pilots", label: "Pilots", role: "pilot" },
      { key: "atc", label: "Air Traffic Control", role: "atc" },
      { key: "ground_operations", label: "Ground Operations", role: "ground_operations" },
      { key: "cabin_crew", label: "Cabin Crew", role: "cabin_crew" },
      { key: "escorts", label: "Escort Pilots", role: "escorts" },
      { key: "coast_guards", label: "Coast Guard", role: "coast_guards" },
      { key: "airport_workers", label: "Airport Workers", role: "airport_workers" }
    ];
    const renderCrewFields = prefix => `<div class="crew-form-grid">${crewRoles.map(role => `
      <fieldset class="crew-role-fieldset"><legend>${escapeHtml(role.label)}${role.key === "pilots" ? " · required" : ""}</legend>
      <div id="${prefix}-crew-${role.key}" class="crew-checkbox-list" aria-describedby="${prefix}-crew-help"></div></fieldset>`).join("")}</div>
      <p class="field-help" id="${prefix}-crew-help">Check everyone assigned to each department. Pilots must have the selected aircraft license; other departments can be left empty.</p>`;
    output.innerHTML = `<article class="card stack"><div><p class="eyebrow">Flight operations</p><h2>Schedule a flight</h2><p class="muted">Assign employees by department. At least one pilot with the matching aircraft license is required; all other roles are optional.</p></div>
      <div class="form-grid"><div class="field"><label for="new-number">Flight number</label><input id="new-number" value="#0001" required><small>Template only; every flight number must be unique.</small></div>
      <div class="field"><label for="new-route-preset">Route preset</label><select id="new-route-preset"><option value="">Choose a preset or use From / To</option>${routePresetOptions}</select><small id="new-route-help">Selecting a preset fills the route and both airports. You can also choose From and To.</small></div>
      <div class="field"><label for="new-route-code">Route code</label><input id="new-route-code" placeholder="Selected route code" readonly></div>
      <div class="field"><label for="new-aircraft">Plane / aircraft</label><input id="new-aircraft" required></div><div class="field"><label for="new-license">Required aircraft license</label><select id="new-license" required><option value="" selected disabled>Choose a license</option>${renderAircraftLicenseOptions()}</select><small>Selecting a license fills the full aircraft name.</small></div>
      <div class="field"><label for="new-origin">From / origin</label><select id="new-origin" required><option value="" selected disabled>Choose origin</option>${airportOptions}</select></div><div class="field"><label for="new-destination">To / destination</label><select id="new-destination" required><option value="" selected disabled>Choose destination</option>${airportOptions}</select></div>
      <div class="field"><label for="new-date">Departure date</label><input id="new-date" type="date" required></div><div class="field"><label for="new-time">Departure time (CET / CEST)</label><input id="new-time" type="time" required><small>Enter Europe/Belgrade local time; Discord shows each member their local time.</small></div>
      <div class="field"><label for="new-arrival">Plane arrival time (CET / CEST)</label><input id="new-arrival" type="time"><small>Aircraft arrival / positioning time</small></div><div class="field"><label for="new-capacity">Passenger capacity</label><input id="new-capacity" type="number" value="15" min="1" max="15" required><small>Maximum 15 passengers; the server has 20 total slots.</small></div>
      <div class="field"><label for="new-gate">Gate</label><input id="new-gate"></div><div class="field"><label for="new-boarding-start">Boarding starts (CET / CEST)</label><input id="new-boarding-start" type="time"></div>
      <div class="field"><label for="new-boarding-end">Boarding ends (CET / CEST)</label><input id="new-boarding-end" type="time"></div></div>
      <div><h3>Assign the flight crew</h3>${renderCrewFields("new")}</div>
      <div class="field"><label for="new-host-info">Flight hosting information</label><textarea id="new-host-info" placeholder="For example: Boarding closes in 3 hours. We need 3 more crew members."></textarea></div>${reasonInput}
      <fieldset class="flight-class-options"><legend>Cabins offered on this flight</legend><p class="muted">Choose the classes this aircraft will carry; select at least one.</p><div class="class-toggle-grid">
        ${flightClasses.map((name,index)=>`<label><input type="checkbox" data-class-offer="${index}">${escapeHtml(name)}</label>`).join("")}</div></fieldset>
      <button class="button primary" id="create-flight">Create flight</button></article>
      <article class="card stack"><div><p class="eyebrow">Crew management</p><h2>Edit crew on a scheduled flight</h2><p class="muted">Change assignments later without recreating the flight. The saved roster also updates the mirrored Discord embed.</p></div>
      <div class="field"><label for="edit-crew-flight">Flight</label><select id="edit-crew-flight">${flights.map(f => `<option value="${f.id}">${escapeHtml(f.flight_number)} · ${escapeHtml(f.origin)} → ${escapeHtml(f.destination)}</option>`).join("") || '<option value="">No flights available</option>'}</select></div>
      ${renderCrewFields("edit")}<div class="field"><label for="edit-crew-reason">Reason for crew change</label><input id="edit-crew-reason" required></div>
      <button class="button primary" id="save-crew" ${flights.length ? "" : "disabled"}>Save crew assignments</button></article>
      <div class="card table-wrap"><table><thead><tr><th>Flight</th><th>Route / aircraft</th><th>Departure</th><th>Status</th><th>Passengers</th><th>Action</th></tr></thead><tbody>
      ${flights.map(f => {
        const cabins = flightClasses.filter(name => f.class_availability?.[name]);
        return `<tr data-flight-row="${f.id}"><td><strong>${escapeHtml(f.flight_number)}</strong></td><td>${escapeHtml(f.route_code || `${f.origin} → ${f.destination}`)}<br><small>${escapeHtml(f.aircraft)} · ${escapeHtml(cabins.join(", ") || "No cabins")}</small></td><td class="tabular-nums">${new Date(f.departure_at).toLocaleString()}</td><td><span class="status-pill status-${f.status.toLowerCase().replace(/\s+/g,"-")}">${escapeHtml(f.status)}</span></td><td><button class="button" data-manifest="${f.id}">Manifest</button></td><td><div class="table-actions"><button class="button" data-load-crew="${f.id}">Edit crew</button><select data-status="${f.id}" aria-label="New status for ${escapeHtml(f.flight_number)}">${["Scheduled","Boarding","Departing","In Air","Landed","Ended","Canceled"].map(s => `<option${s===f.status?" selected":""}>${s}</option>`).join("")}</select><button class="button" data-set-status="${f.id}">Update</button></div></td></tr>`;
      }).join("") || '<tr><td colspan="6"><div class="empty-state">No flights have been scheduled.</div></td></tr>'}
      </tbody></table></div><section id="manifest-details" class="stack" aria-live="polite"></section>
      <article class="card stack"><div><p class="eyebrow">Approval queue</p><h2>Post-flight £5,000 rewards</h2><p class="muted">Review eligible crew and booked passengers. Rewards are paid only after approval.</p></div>${rewardMarkup}</article>
      <article class="card"><h2>Private jet charter requests</h2>${jetResult.data.map(item=>`<p>${item.priority?'<span class="status-pill status-review">VIP priority</span> ':''}${escapeHtml(item.jet_name)} · ${escapeHtml(item.display_name)} · ${new Date(item.requested_at).toLocaleString()} <button class="button" data-claim-jet="${item.request_id}">Claim</button> <button class="button" data-cancel-jet="${item.request_id}">Cancel · refund charter</button></p>`).join("")||"No requests."}</article>`;
    async function refreshCrew(prefix, requiredLicense, selectedAssignments) {
      const { data: candidates, error: candidateError } = await db.rpc("get_flight_crew_candidates", { required_aircraft: requiredLicense || "" });
      if (candidateError) return fail(candidateError);
      for (const role of crewRoles) {
        const container = qs(`#${prefix}-crew-${role.key}`);
        const selected = selectedAssignments
          ? selectedAssignments.filter(assignment => assignment.department_key === role.key).map(assignment => assignment.user_id)
          : Array.from(container.querySelectorAll("input:checked"), input => input.value);
        const eligible = (candidates || []).filter(person =>
          person.department_keys?.includes(role.role)
          && (role.key !== "pilots" || (!!requiredLicense && person.licensed_aircraft?.includes(requiredLicense)))
        );
        container.innerHTML = eligible.map(person => `<label class="crew-checkbox"><input type="checkbox" value="${escapeHtml(person.user_id)}"${selected.includes(person.user_id) ? " checked" : ""}><span>${escapeHtml(person.display_name)}</span></label>`).join("")
          || '<p class="muted">No eligible employees listed.</p>';
      }
    }
    function selectedCrew(prefix) {
      return Object.fromEntries(crewRoles.map(role => [
        role.key,
        Array.from(qs(`#${prefix}-crew-${role.key}`).querySelectorAll("input:checked"), input => input.value)
      ]));
    }
    async function loadCrewForFlight(flightId) {
      const flight = flights.find(item => item.id === flightId);
      if (!flight) return;
      const currentAssignments = assignments.filter(assignment => assignment.flight_id === flightId);
      await refreshCrew("edit", flight.required_license, currentAssignments);
      qs("#edit-crew-flight").value = flightId;
    }
    await refreshCrew("new", qs("#new-license").value.trim());
    if (flights.length) await loadCrewForFlight(qs("#edit-crew-flight").value);
    const routePreset = qs("#new-route-preset");
    const routeCodeInput = qs("#new-route-code");
    const routeHelp = qs("#new-route-help");
    routePreset.addEventListener("change", () => {
      const selectedRoute = flightRoutes.find(route => route.id === routePreset.value);
      if (!selectedRoute) {
        routeCodeInput.value = "";
        routeHelp.textContent = "Choose a preset or a matching From / To pair.";
        return;
      }
      qs("#new-origin").value = selectedRoute.origin;
      qs("#new-destination").value = selectedRoute.destination;
      routeCodeInput.value = selectedRoute.routeCode;
      routeHelp.textContent = `${selectedRoute.group} route selected; route code and airports filled in.`;
    });
    const updateRouteFromAirports = () => {
      const origin = qs("#new-origin").value;
      const destination = qs("#new-destination").value;
      if (!origin || !destination) return;
      const matches = flightRoutes.filter(route => route.origin === origin && route.destination === destination);
      if (matches.length === 1) {
        routePreset.value = matches[0].id;
        routeCodeInput.value = matches[0].routeCode;
        routeHelp.textContent = `${matches[0].group} route matched automatically.`;
      } else if (matches.length > 1) {
        routePreset.value = "";
        routeCodeInput.value = "";
        routeHelp.textContent = "More than one route uses this airport pair. Choose the correct service in Route preset.";
      } else {
        routePreset.value = "";
        routeCodeInput.value = "";
        routeHelp.textContent = "No preset route matches this pair. Choose a listed route.";
      }
    };
    qs("#new-origin").addEventListener("change", updateRouteFromAirports);
    qs("#new-destination").addEventListener("change", updateRouteFromAirports);
    qs("#new-license").addEventListener("change", () => {
      const aircraftName = aircraftNamesByLicense[qs("#new-license").value];
      if (aircraftName) qs("#new-aircraft").value = aircraftName;
      refreshCrew("new", qs("#new-license").value.trim());
    });
    qs("#edit-crew-flight").addEventListener("change", () => loadCrewForFlight(qs("#edit-crew-flight").value));
    output.querySelectorAll("[data-load-crew]").forEach(button => button.onclick = () => {
      qs("#edit-crew-flight").value = button.dataset.loadCrew;
      loadCrewForFlight(button.dataset.loadCrew);
      qs("#edit-crew-flight").scrollIntoView({ behavior: "smooth", block: "center" });
    });
    qs("#create-flight").onclick = async () => {
      const departureDate = qs("#new-date").value;
      const departureTime = qs("#new-time").value;
      const crewAssignments = selectedCrew("new");
      if (!departureDate || !departureTime || !qs("#new-number").value.trim() || !qs("#new-license").value.trim()
        || !qs("#new-aircraft").value.trim() || !qs("#new-origin").value.trim() || !qs("#new-destination").value.trim()
        || !routeCodeInput.value.trim()) {
        return showMessage(qs("#staff-message"), "Flight number, a valid preset route, plane, required license, and departure date/time are required.", true);
      }
      if (!crewAssignments.pilots.length) return showMessage(qs("#staff-message"), "Assign at least one pilot with the selected aircraft license.", true);
      const classAvailability = Object.fromEntries(flightClasses.map((name,index) => [name, qs(`[data-class-offer="${index}"]`).checked]));
      if (!Object.values(classAvailability).some(Boolean)) return showMessage(qs("#staff-message"), "Choose at least one cabin class for this flight.", true);
      let departureAt;
      try {
        departureAt = localDateTimeToUtcIso(departureDate, departureTime, "Europe/Belgrade");
      } catch (timeError) {
        return showMessage(qs("#staff-message"), timeError.message || String(timeError), true);
      }
      const payload = {
        flight_number: qs("#new-number").value.trim(),
        route_code: routeCodeInput.value.trim(),
        aircraft: qs("#new-aircraft").value.trim(),
        aircraft_arrival_time: qs("#new-arrival").value,
        origin: qs("#new-origin").value.trim(),
        destination: qs("#new-destination").value.trim(),
        required_license: qs("#new-license").value.trim(),
        departure_at: departureAt,
        flight_date: departureDate,
        display_time: departureTime,
        gate: qs("#new-gate").value.trim(),
        boarding_begins: qs("#new-boarding-start").value,
        boarding_ends: qs("#new-boarding-end").value,
        passenger_capacity: Number(qs("#new-capacity").value),
        crew_assignments: crewAssignments,
        class_availability: classAvailability,
        host_info: qs("#new-host-info").value.trim(),
        reason: qs("[data-reason]").value.trim()
      };
      const { error: rpcError } = await db.rpc("create_flight", { flight_data: payload });
      if (rpcError) return fail(rpcError);
      success("Flight scheduled."); renderFlights();
    };
    qs("#save-crew").onclick = async () => {
      const flightId = qs("#edit-crew-flight").value;
      const crewAssignments = selectedCrew("edit");
      const reason = qs("#edit-crew-reason").value.trim();
      if (!flightId) return showMessage(qs("#staff-message"), "Select a flight to update.", true);
      if (!crewAssignments.pilots.length) return showMessage(qs("#staff-message"), "Every scheduled flight must have at least one assigned pilot.", true);
      if (!reason) return showMessage(qs("#staff-message"), "Enter a reason for this crew change.", true);
      const { error: saveError } = await db.rpc("set_flight_assignments", {
        target_flight: flightId,
        crew_data: crewAssignments,
        reason
      });
      if (saveError) return fail(saveError);
      success("Flight crew assignments updated."); renderFlights();
    };
    output.querySelectorAll("[data-set-status]").forEach(button => button.onclick = async () => {
      const status = qs(`[data-status="${button.dataset.setStatus}"]`).value;
      const reason = prompt("Required reason for this status change:");
      if (!reason) return;
      const { error: rpcError } = await db.rpc("set_flight_status", { target_flight: button.dataset.setStatus, new_status: status, reason });
      if (rpcError) return fail(rpcError);
      success("Flight status updated."); renderFlights();
    });
    output.querySelectorAll("[data-approve-wallet-rewards]").forEach(button => button.onclick = async () => {
      const reason=prompt("Reason for approving this wallet reward batch:");
      if(reason===null)return;
      if(!reason.trim())return showMessage(qs("#staff-message"),"An approval reason is required.",true);
      if(!window.confirm("Approve £5,000 for each eligible member in this flight's reward batch? The payout will be recorded in the audit log."))return;
      button.disabled=true;
      const {data:approvedCount,error:approvalError}=await db.rpc("approve_flight_wallet_rewards",{
        target_flight:button.dataset.approveWalletRewards,
        reason:reason.trim()
      });
      if(approvalError){button.disabled=false;return fail(approvalError);}
      success(`Wallet rewards approved for ${Number(approvedCount)} member(s).`);
      renderFlights();
    });
    async function loadManifest(flightId) {
      const flight = flights.find(item => item.id === flightId);
      const [{ data, error: manifestError }, { data: directory, error: directoryError }, { data: orders, error: ordersError }] = await Promise.all([
        db.from("bookings").select("id,user_id,ticket_class,seat_number,boarding_code,status,priority_boarding,boarded_at").eq("flight_id", flightId),
        db.rpc("get_staff_directory"),
        db.from("flight_menu_orders").select("booking_id,order_kind,order_number,items,total_price").eq("flight_id", flightId).order("created_at")
      ]);
      if (manifestError || directoryError || ordersError) return fail(manifestError || directoryError || ordersError);
      const people = Object.fromEntries(directory.map(person => [person.user_id,person]));
      const ordersByBooking = orders.reduce((grouped,order) => {
        (grouped[order.booking_id] ||= []).push(order);
        return grouped;
      }, {});
      const sorted = [...data].sort((a,b) => Number(b.priority_boarding)-Number(a.priority_boarding));
      const panel = qs("#manifest-details");
      panel.innerHTML = `<article class="card stack"><div class="card-heading"><div><p class="eyebrow">Passenger manifest &amp; meals</p><h2>${escapeHtml(flight?.flight_number || "Flight")}</h2></div>
        <span class="status-pill status-${(flight?.status || "").toLowerCase().replace(/\s+/g,"-")}">${escapeHtml(flight?.status || "")}</span></div>
        <p class="muted">Confirm who boarded before ending the flight. Confirmed passengers earn BA Miles once the flight ends.</p>
        ${sorted.length ? sorted.map(row => {
          const passengerName = people[row.user_id]?.roblox_username || people[row.user_id]?.discord_display_name || "Passenger";
          const service = (ordersByBooking[row.id] || []).map(order => {
            const chosen = Object.entries(order.items || {}).flatMap(([category,items]) => items.map(item => `${category}: ${item}`)).join(" · ");
            return `<div class="manifest-order"><strong>${order.order_kind === "complimentary_snack" ? "Complimentary snack" : `Meal service ${order.order_number}`}</strong><span>${escapeHtml(chosen)} · ${window.BA.money(order.total_price)}</span></div>`;
          }).join("") || '<span class="muted">No menu orders</span>';
          const canConfirm = ["Boarding","Departing","In Air","Landed"].includes(flight?.status) && ["Booked","Flown"].includes(row.status);
          const attendanceStatus = row.boarded_at ? `Boarded · ${new Date(row.boarded_at).toLocaleString()}` : "Not confirmed boarded";
          return `<div class="manifest-live-passenger"><div class="manifest-live-heading"><div><strong>${row.priority_boarding ? '<span class="status-pill status-open">Priority Boarding</span> · ' : ""}${escapeHtml(row.seat_number)} · ${escapeHtml(passengerName)}</strong><div class="muted">${escapeHtml(row.ticket_class)} · Pass ${escapeHtml(row.boarding_code)} · ${escapeHtml(row.status)}</div></div>
            <div class="table-actions"><span class="status-pill ${row.boarded_at ? "status-open" : "status-pending"}">${escapeHtml(attendanceStatus)}</span>
            <button class="button" data-mark-boarded="${escapeHtml(row.id)}" data-boarded="${row.boarded_at ? "true" : "false"}" ${canConfirm ? "" : "disabled"}>${row.boarded_at ? "Undo confirmation" : "Confirm boarded"}</button></div></div>
            <div class="manifest-orders">${service}</div></div>`;
        }).join("") : '<div class="empty-state">No passengers booked.</div>'}
      </article>`;
      panel.querySelectorAll("[data-mark-boarded]").forEach(button => button.onclick = async () => {
        button.disabled = true;
        const boarded = button.dataset.boarded !== "true";
        const { error: attendanceError } = await db.rpc("set_passenger_boarded", {
          target_booking: button.dataset.markBoarded,
          boarded
        });
        if (attendanceError) {
          button.disabled = false;
          return fail(attendanceError);
        }
        success(boarded ? "Passenger marked as boarded. Miles are awarded when the flight ends." : "Boarding confirmation removed.");
        await loadManifest(flightId);
      });
    }
    output.querySelectorAll("[data-manifest]").forEach(button => button.onclick = () => loadManifest(button.dataset.manifest));
    output.querySelectorAll("[data-claim-jet]").forEach(button=>button.onclick=async()=>{
      const reason=prompt("Claim note:");
      if(!reason)return;
      const {error:e}=await db.rpc("claim_jet_request",{request_id:button.dataset.claimJet,reason});
      if(e)return fail(e);success("Charter claimed.");renderFlights();
    });
    output.querySelectorAll("[data-cancel-jet]").forEach(button=>button.onclick=async()=>{
      const reason=prompt("Reason for canceling and fully refunding this charter request:");
      if(!reason)return;
      const {error:e}=await db.rpc("cancel_jet_request",{request_id:button.dataset.cancelJet,reason});
      if(e)return fail(e);success("Charter ticket restored to the member.");renderFlights();
    });
  }
  async function renderApplications() {
    const [{ data: apps, error }, { data: directory, error: directoryError }] = await Promise.all([
      db.from("applications").select("id,user_id,application_role,answers,status,submitted_at").in("status", ["Pending","Interview"]).order("submitted_at"),
      db.rpc("get_staff_directory")
    ]);
    const { data: settings, error: settingsError } = await db.from("system_settings").select("setting_key,setting_value").like("setting_key","application_open_%");
    if (error || settingsError || directoryError) return fail(error || settingsError || directoryError);
    const people = Object.fromEntries(directory.map(person => [person.user_id,person]));
    output.innerHTML = `<article class="card application-settings"><div><p class="eyebrow">Hiring status</p><h2>Application availability</h2><p class="muted">Toggle each role independently.</p></div><div class="availability-grid">${settings.map(item => `<label class="availability-row"><span>${escapeHtml(item.setting_key.replace("application_open_",""))}</span><span class="availability-control"><span class="badge ${item.setting_value === true ? "status-open" : "status-closed"}">${item.setting_value === true ? "Open" : "Closed"}</span><input type="checkbox" data-open-setting="${escapeHtml(item.setting_key)}" aria-label="Toggle ${escapeHtml(item.setting_key.replace("application_open_",""))}" ${item.setting_value === true ? "checked" : ""}></span></label>`).join("")}</div></article>
      ${apps.length ? apps.map(app => `<article class="card stack application-review-card" data-app="${app.id}"><div class="review-heading"><div><span class="status-pill status-${app.status.toLowerCase()}">${escapeHtml(app.status)}</span><h2>${escapeHtml(app.application_role)}</h2></div>
        <div class="review-applicant"><strong>${escapeHtml(people[app.user_id]?.roblox_username || people[app.user_id]?.discord_display_name || app.user_id)}</strong><small class="tabular-nums">${new Date(app.submitted_at).toLocaleString()}</small></div></div>
        ${renderApplicationAnswers(app.answers, app.application_role)}${reasonInput}
        <div class="table-actions"><button class="button primary" data-review="Accepted">Accept</button><button class="button" data-review="Interview">Interview</button><button class="button danger" data-review="Denied">Deny</button></div></article>`).join("") : '<article class="card empty-state"><strong>Queue is clear</strong>No pending applications need review.</article>'}`;
    output.querySelectorAll("[data-open-setting]").forEach(input => input.onchange = async () => {
      const role = input.dataset.openSetting.replace("application_open_","");
      const reason = prompt(`Required reason for changing ${role} applications:`);
      if (!reason) { input.checked = !input.checked; return; }
      const { error: setError } = await db.rpc("set_application_open", { role_name: role, is_open: input.checked, reason });
      if (setError) { input.checked = !input.checked; return fail(setError); }
      success(`${role} application setting updated.`);
    });
    output.querySelectorAll("[data-review]").forEach(button => button.onclick = async () => {
      const app = button.closest("[data-app]");
      const { error: reviewError } = await db.rpc("review_application", { app_id: app.dataset.app, decision: button.dataset.review, notes: qs("[data-reason]", app).value.trim() });
      if (reviewError) return fail(reviewError);
      success(`Application ${button.dataset.review.toLowerCase()}.`); renderApplications();
    });
  }
  async function renderEmployees() {
    const [users, ranks, licenses, shifts, openShifts, shiftReview] = await Promise.all([
      db.from("users").select("id,discord_display_name,roblox_username,rank_id,custom_robux_rate,robux_owed,total_robux_earned,ranks(rank_key,display_name,hourly_robux_rate)").order("discord_display_name"),
      db.from("ranks").select("id,rank_key,display_name").order("sort_order"),
      db.from("aircraft_licenses").select("id,user_id,aircraft").order("aircraft"),
      db.from("clock_sessions").select("id,user_id,flight_id,clocked_in_at,clocked_out_at,flights(flight_number)").order("clocked_in_at",{ascending:false}).limit(50),
      db.from("clock_sessions").select("id,user_id,flight_id,clocked_in_at,clocked_out_at,flights(flight_number)").is("clocked_out_at",null).order("clocked_in_at"),
      db.rpc("get_open_shift_review")
    ]);
    const error = [users,ranks,licenses,shifts,openShifts,shiftReview].find(result=>result.error)?.error;
    if (error) return fail(error);
    const employeeNames = new Map(users.data.map(user => [
      user.id,
      user.roblox_username || user.discord_display_name || user.id
    ]));
    const flaggedShifts = new Set(shiftReview.data.filter(item=>item.over_safety_cap).map(item=>item.session_id));
    output.innerHTML = `<article class="card table-wrap"><h2>Employee roster & pay</h2><table><thead><tr><th>Employee</th><th>Rank</th><th>Custom Robux/hr</th><th>Owed</th><th>Action</th></tr></thead><tbody>${users.data.map(user => `<tr data-user="${user.id}"><td><strong>${escapeHtml(user.roblox_username || user.discord_display_name || user.id)}</strong></td><td><select data-rank aria-label="Rank for ${escapeHtml(user.discord_display_name || user.id)}"><option value="" ${user.rank_id ? "" : "selected"}>No rank</option>${ranks.data.map(rank=>`<option value="${rank.id}" ${rank.id===user.rank_id?"selected":""}>${escapeHtml(rank.display_name)}</option>`).join("")}</select></td><td><input data-rate class="compact-input numeric" type="number" min="0" step="0.01" value="${user.custom_robux_rate ?? ""}" placeholder="Rank default" aria-label="Custom Robux per hour"></td><td class="numeric"><strong>${Number(user.robux_owed).toLocaleString()}</strong></td><td><div class="table-actions"><button class="button" data-save-employee>Save</button><button class="button primary" data-paid>Mark Paid</button></div></td></tr>`).join("") || '<tr><td colspan="5"><div class="empty-state">No employee records found.</div></td></tr>'}</tbody></table></article>
      <article class="card"><p class="eyebrow">Fleet clearances</p><h2>Aircraft licenses</h2><div class="license-roster">${licenses.data.map(item=>`<div class="license-roster-row"><span>${escapeHtml(employeeNames.get(item.user_id) || "Employee")}</span><span class="license-chip">${escapeHtml(item.aircraft)}</span><button class="button" data-remove-license="${item.id}">Remove</button></div>`).join("")||'<p class="empty-state">No aircraft licenses have been assigned.</p>'}</div>
      <div class="form-grid license-form"><select id="license-user" aria-label="Choose employee">${users.data.map(u=>`<option value="${u.id}">${escapeHtml(u.roblox_username||u.discord_display_name||u.id)}</option>`).join("")}</select><select id="license-aircraft" aria-label="Aircraft license" required><option value="" selected disabled>Choose a license</option>${renderAircraftLicenseOptions()}</select><input id="license-reason" placeholder="Required reason" aria-label="Reason"><button class="button primary" id="add-license">Add license</button></div></article>
      <article class="card"><div class="card-heading"><div><p class="eyebrow">Safety review</p><h2>Open shifts</h2></div><span class="pill">${openShifts.data.length} open</span></div>${openShifts.data.map(item=>`<div class="shift-review-row">${flaggedShifts.has(item.id)?'<span class="badge status-urgent">Over safety cap</span> ':''}<span><strong>${escapeHtml(employeeNames.get(item.user_id) || item.user_id)}</strong><small>${escapeHtml(item.flights?.flight_number||"Shift")} · Since ${new Date(item.clocked_in_at).toLocaleString()}</small></span><button class="button" data-adjust-shift="${item.id}">Adjust times</button></div>`).join("")||'<div class="empty-state">No open shifts to review.</div>'}</article>
      <article class="card"><p class="eyebrow">Recent activity</p><h2>Shift history</h2>${shifts.data.map(item=>`<div class="shift-review-row"><span><strong>${escapeHtml(employeeNames.get(item.user_id) || item.user_id)}</strong><small>${escapeHtml(item.flights?.flight_number||"Shift")} · ${new Date(item.clocked_in_at).toLocaleString()} → ${item.clocked_out_at?new Date(item.clocked_out_at).toLocaleString():"Open"}</small></span><button class="button" data-adjust-shift="${item.id}">Edit times</button></div>`).join("")||'<div class="empty-state">No shifts recorded.</div>'}</article>
      `;
    output.querySelectorAll("[data-save-employee]").forEach(button=>button.onclick=async()=>{
      const row=button.closest("[data-user]");
      const reason=prompt("Required reason for rank change:");
      if (!reason) return;
      const {error: e1}=await db.rpc("manage_employee",{target_user:row.dataset.user, action_name:"set_rank", value:qs("[data-rank]",row).value, reason});
      if(e1)return fail(e1);
      const raw=qs("[data-rate]",row).value;
      const {error: e2}=await db.rpc("set_user_pay_rate",{target_user:row.dataset.user,new_rate:raw===""?null:Number(raw),reason});
      if(e2)return fail(e2);
      success("Employee record updated.");renderEmployees();
    });
    output.querySelectorAll("[data-paid]").forEach(button=>button.onclick=async()=>{
      const reason=prompt("Payout receipt note:");
      if(!reason)return;
      const {error: e}=await db.rpc("mark_paid",{target_user:button.closest("[data-user]").dataset.user,note:reason});
      if(e)return fail(e);success("Payout receipt logged.");renderEmployees();
    });
    qs("#add-license").onclick=async()=>{
      const license=qs("#license-aircraft").value;
      if(!license)return showMessage(qs("#staff-message"),"Choose an aircraft license.",true);
      const {error:e}=await db.rpc("manage_employee",{target_user:qs("#license-user").value,action_name:"add_license",value:license,reason:qs("#license-reason").value.trim()});
      if(e)return fail(e);success("License added.");renderEmployees();
    };
    output.querySelectorAll("[data-remove-license]").forEach(button=>button.onclick=async()=>{
      const reason=prompt("Reason for removing this license:");
      if(!reason)return;
      const {error:e}=await db.rpc("manage_employee",{target_user:session.user.id,action_name:"remove_license",value:button.dataset.removeLicense,reason});
      if(e)return fail(e);success("License removed.");renderEmployees();
    });
    output.querySelectorAll("[data-adjust-shift]").forEach(button=>button.onclick=async()=>{
      const shift=shifts.data.find(item=>item.id===button.dataset.adjustShift);
      const start=prompt("Clock-in timestamp (ISO 8601):",new Date(shift.clocked_in_at).toISOString());
      if(start===null)return;
      const end=prompt("Clock-out timestamp (ISO 8601); leave blank to keep the shift open:",shift.clocked_out_at?new Date(shift.clocked_out_at).toISOString():"");
      if(end===null)return;
      const reason=prompt("Required reason for adjusting this shift:");
      if(!reason)return;
      const startTime=new Date(start);const endTime=end.trim()?new Date(end):null;
      if(Number.isNaN(startTime.getTime())||(endTime&&Number.isNaN(endTime.getTime())))return showMessage(qs("#staff-message"),"Enter valid ISO timestamps.",true);
      const {error:e}=await db.rpc("adjust_clock_session",{session_id:button.dataset.adjustShift,new_clocked_in_at:startTime.toISOString(),new_clocked_out_at:endTime?endTime.toISOString():null,reason});
      if(e)return fail(e);success("Shift times updated.");renderEmployees();
    });
  }
  async function renderStaffAccess() {
    const [{data:members,error:membersError},{data:roleRows,error:rolesError}] = await Promise.all([
      db.from("users").select("id,discord_display_name,roblox_username").order("discord_display_name"),
      db.from("user_roles").select("user_id,app_roles(role_key,display_name,staff_tier)")
    ]);
    if(membersError || rolesError)return fail(membersError || rolesError);
    const editableMembers = members.filter(member => member.id !== session.user.id);
    const currentTiers = new Map();
    for (const row of roleRows || []) {
      const currentTier = Number(row.app_roles?.staff_tier || 0);
      if (currentTier > Number(currentTiers.get(row.user_id) || 0)) currentTiers.set(row.user_id, currentTier);
    }
    const tierLabels = {
      0: "No Staff Panel access",
      1: "Tier 1 - Flight Host",
      2: "Tier 2 - HR / Applications",
      3: "Tier 3 - Employee Management",
      4: "Tier 4 - Full Admin"
    };
    const memberOptions = editableMembers.map(member => {
      const name = member.roblox_username || member.discord_display_name || member.id;
      return `<option value="${escapeHtml(member.id)}">${escapeHtml(name)}</option>`;
    }).join("");
    output.innerHTML = `<article class="card stack"><div><p class="eyebrow">Per-member permissions</p><h2>Staff Access</h2>
      <p class="muted">Choose one maximum portal staff tier for a member. Higher tiers include all lower-tier tools. The generic Discord Staff role alone does not grant panel access. Employee and Discord roles are left unchanged.</p></div>
      ${editableMembers.length ? `<div class="form-grid">
        <div class="field"><label for="staff-access-member">Member</label><select id="staff-access-member">${memberOptions}</select></div>
        <div class="field"><label for="staff-access-tier">Portal access tier</label><select id="staff-access-tier">
          ${Object.entries(tierLabels).map(([value,label]) => `<option value="${value}">${escapeHtml(label)}</option>`).join("")}
        </select></div>
        <div class="field"><label for="staff-access-reason">Reason for change</label><input id="staff-access-reason" maxlength="300" required></div>
      </div>
      <p id="staff-access-current" class="muted"></p>
      <button id="save-staff-access" class="button primary">Save member access</button>`
      : '<div class="empty-state">No other portal members are available to manage.</div>'}</article>`;
    if (!editableMembers.length) return;
    const memberSelect = qs("#staff-access-member");
    const tierSelect = qs("#staff-access-tier");
    const updateCurrentTier = () => {
      const currentTier = Number(currentTiers.get(memberSelect.value) || 0);
      tierSelect.value = String(currentTier);
      qs("#staff-access-current").textContent = `Current access: ${tierLabels[currentTier]}.`;
    };
    memberSelect.addEventListener("change", updateCurrentTier);
    updateCurrentTier();
    qs("#save-staff-access").onclick = async () => {
      const targetUser = memberSelect.value;
      const targetTier = Number(tierSelect.value);
      const reason = qs("#staff-access-reason").value.trim();
      if (!targetUser) return showMessage(qs("#staff-message"), "Choose a member.", true);
      if (!reason) return showMessage(qs("#staff-message"), "Reason is required.", true);
      const member = editableMembers.find(item => item.id === targetUser);
      const name = member?.roblox_username || member?.discord_display_name || "this member";
      if (!window.confirm(`Set ${name} to ${tierLabels[targetTier]}? Their existing portal staff-tier role will be replaced.`)) return;
      const button = qs("#save-staff-access");
      button.disabled = true;
      const {error: accessError} = await db.rpc("set_member_staff_tier", {
        target_user: targetUser,
        target_tier: targetTier,
        reason
      });
      button.disabled = false;
      if (accessError) return fail(accessError);
      success(`${name}'s portal staff access is now ${tierLabels[targetTier]}.`);
      render("staff-access");
    };
  }
  async function renderSettings() {
    const [{data:settings,error}, {data:flights,error:flightError}, {data:healthRows,error:healthError}, {data:walletUsers,error:walletUsersError}] = await Promise.all([
      db.from("system_settings").select("setting_key,setting_value,description").order("setting_key"),
      db.from("flights").select("id,flight_number,origin,destination,departure_at,status,host_info").order("departure_at",{ascending:false}).limit(50),
      db.rpc("get_bot_health"),
      db.from("users").select("id,discord_display_name,roblox_username,wallet_balance").order("discord_display_name")
    ]);
    if(error || flightError || healthError || walletUsersError)return fail(error || flightError || healthError || walletUsersError);
    const health = healthRows?.[0];
    const groups = [
      { title: "Payroll & rank rates", matches: key => key === "base_robux_rate" || key === "rank_rates" },
      { title: "Applications & employee safety", matches: key => key.startsWith("application_open_") || key === "reapply_cooldown_days" || key === "shift_safety_cap_hours" },
      { title: "Store prices, expiry, memberships & in-flight menu", matches: key => ["class_unlock_prices","ticket_prices","ticket_expiry_days","charter_tickets","charter_expiry_days","membership_tiers","inflight_menu"].includes(key) },
      { title: "Passenger BA Miles & badges", matches: key => ["passenger_miles_per_flight","passenger_miles_badges","passenger_miles_shop"].includes(key) },
      { title: "Discord role mapping & channels", matches: key => ["discord_role_ids","discord_role_names","discord_channel_ids"].includes(key) }
    ];
    const settingsMarkup = groups.map(group => {
      const entries = settings.filter(item => group.matches(item.setting_key));
      return entries.length ? `<article class="card setting-group"><div><p class="eyebrow">System variables</p><h2>${group.title}</h2></div>${entries.map(item=>`<div class="field setting-field"><label>${escapeHtml(item.setting_key)}<small>${escapeHtml(item.description)}</small></label><textarea data-setting="${escapeHtml(item.setting_key)}" spellcheck="false">${escapeHtml(JSON.stringify(item.setting_value))}</textarea></div>`).join("")}</article>` : "";
    }).join("");
    const walletUserOptions = walletUsers.map(user => {
      const name = user.roblox_username || user.discord_display_name || user.id;
      const balance = Number(user.wallet_balance || 0).toLocaleString("en-GB");
      return `<option value="${user.id}">${escapeHtml(name)} · £${balance}</option>`;
    }).join("");
    const walletAdjustmentMarkup = `<article class="card stack">
      <div><p class="eyebrow">Wallet controls</p><h2>Manual £ wallet adjustment</h2>
      <p class="muted">Positive amounts add wallet funds; negative amounts deduct them. The balance cannot go below £0. Every adjustment requires a reason and is added to the audit log.</p></div>
      <div class="form-grid"><div class="field"><label for="wallet-target">Member</label><select id="wallet-target" ${walletUsers.length ? "" : "disabled"}>${walletUserOptions}</select></div>
      <div class="field"><label for="wallet-adjustment">Amount in whole pounds</label><input id="wallet-adjustment" type="number" step="1" placeholder="Example: 500 or -100"></div>
      <div class="field"><label for="wallet-reason">Reason</label><input id="wallet-reason" maxlength="300" placeholder="Required audit note"></div></div>
      <button id="adjust-wallet" class="button primary" ${walletUsers.length ? "" : "disabled"}>Apply adjustment</button></article>`;
    const flightInfoMarkup = flights.length ? flights.map(flight => `<div class="flight-info-editor" data-host-flight="${flight.id}">
      <div class="flight-info-heading"><strong>${escapeHtml(flight.flight_number)} · ${escapeHtml(flight.origin)} → ${escapeHtml(flight.destination)}</strong><small>${escapeHtml(flight.status)} · ${new Date(flight.departure_at).toLocaleString()}</small></div>
      <div class="field"><label>Public flight-card information</label><textarea data-host-info maxlength="1000" placeholder="Example: Boarding closes in 3 hours · 3 more crew members wanted">${escapeHtml(flight.host_info || "")}</textarea></div>
      <div class="setting-footer"><div class="field"><label>Reason for this change</label><input data-host-info-reason placeholder="Required audit note"></div><button class="button primary" data-save-host-info>Save flight information</button></div>
    </div>`).join("") : '<div class="empty-state">No flights are available to annotate yet.</div>';
    output.innerHTML=`<article class="card stack bot-health-card"><div class="card-heading"><div><p class="eyebrow">Live integration</p><h2>Discord bot & sync health</h2><p class="muted">Queue counts include pending and currently processing jobs.</p></div><button id="refresh-bot-health" class="button">Refresh</button></div><div id="bot-health-content"></div></article>
      ${walletAdjustmentMarkup}<div class="settings-grid">${settingsMarkup}</div>
      <article class="card setting-footer"><div class="field"><label for="settings-reason">Reason for changes</label><input id="settings-reason" placeholder="Required audit note"></div><button id="save-settings" class="button primary">Save all settings</button><button id="manual-sync" class="button">Resync Discord roles</button></article>
      <article class="card stack"><div><p class="eyebrow">Flight-host messaging</p><h2>Public flight information</h2><p class="muted">This text appears on the selected flight’s public detail card. Full Admin only.</p></div>${flightInfoMarkup}</article>
      <article class="card table-wrap audit-card"><div class="audit-heading"><div><p class="eyebrow">Accountability</p><h2>Audit log</h2></div><input id="audit-search" placeholder="Search all changes" aria-label="Search audit log"></div><table><thead><tr><th>Time</th><th>Actor</th><th>Target</th><th>Field</th><th>Before → after</th><th>Reason</th></tr></thead><tbody id="audit-rows"><tr><td colspan="6"><div class="skeleton-row"></div></td></tr></tbody></table><div class="audit-load"><button id="audit-more" class="button" hidden>Load more</button></div></article>`;
    function renderBotHealth(data) {
      const online = data?.bot_online === true;
      const stat = (label, value) => `<div class="detail-cell"><span class="detail-label">${label}</span><span class="detail-value">${value}</span></div>`;
      qs("#bot-health-content").innerHTML = `<div class="bot-health-grid">
        ${stat("Bot status", `<span class="status-pill ${online ? "status-open" : "status-closed"}">${online ? "Online" : "Offline / not configured"}</span>`)}
        ${stat("Last heartbeat", data?.last_heartbeat_at ? new Date(data.last_heartbeat_at).toLocaleString() : "No heartbeat received")}
        ${stat("Role sync waiting", Number(data?.role_waiting || 0))}
        ${stat("Role sync failed", Number(data?.role_failed || 0))}
        ${stat("Flight sync waiting", Number(data?.flight_waiting || 0))}
        ${stat("Flight sync failed", Number(data?.flight_failed || 0))}
        ${stat("Last successful sync", data?.last_successful_sync ? new Date(data.last_successful_sync).toLocaleString() : "No successful sync recorded")}
        ${data?.discord_guild_id ? stat("Connected server ID", escapeHtml(data.discord_guild_id)) : ""}
      </div>${data?.latest_error ? `<p class="bot-health-error"><strong>Latest sync error:</strong> ${escapeHtml(data.latest_error)}</p>` : ""}`;
    }
    renderBotHealth(health);
    qs("#adjust-wallet").onclick=async()=>{
      const targetUser=qs("#wallet-target").value;
      const amount=Number(qs("#wallet-adjustment").value);
      const reason=qs("#wallet-reason").value.trim();
      if(!targetUser)return showMessage(qs("#staff-message"),"Choose a member.",true);
      if(!Number.isSafeInteger(amount)||amount===0)return showMessage(qs("#staff-message"),"Enter a non-zero whole-pound amount.",true);
      if(!reason)return showMessage(qs("#staff-message"),"Reason is required.",true);
      const target=walletUsers.find(user=>user.id===targetUser);
      const targetName=target?.roblox_username||target?.discord_display_name||"this member";
      const action=amount>0?`add £${amount.toLocaleString("en-GB")} to`:`deduct £${Math.abs(amount).toLocaleString("en-GB")} from`;
      if(!window.confirm(`Confirm ${action} ${targetName}'s wallet? This action will be recorded in the audit log.`))return;
      const button=qs("#adjust-wallet");
      button.disabled=true;
      const {data:newBalance,error:adjustError}=await db.rpc("adjust_wallet_balance",{
        target_user:targetUser,
        adjustment_amount:amount,
        reason
      });
      button.disabled=false;
      if(adjustError)return fail(adjustError);
      success(`${targetName}'s wallet updated. New balance: £${Number(newBalance).toLocaleString("en-GB")}.`);
      renderSettings();
    };
    qs("#refresh-bot-health").onclick = async () => {
      const button = qs("#refresh-bot-health");
      button.disabled = true;
      const { data, error: refreshError } = await db.rpc("get_bot_health");
      button.disabled = false;
      if (refreshError) return fail(refreshError);
      renderBotHealth(data?.[0]);
    };
    let auditOffset=0;
    let auditLoading=false;
    const formatAuditValue=value=>{
      if(value==null)return "—";
      const redactIds=item=>{
        if(Array.isArray(item))return item.map(redactIds);
        if(item&&typeof item==="object")return Object.fromEntries(Object.entries(item)
          .filter(([key])=>key!=="id"&&!key.endsWith("_id"))
          .map(([key,child])=>[key,redactIds(child)]));
        return item;
      };
      return JSON.stringify(redactIds(value));
    };
    async function loadAudit(reset) {
      if(auditLoading)return;
      auditLoading=true;
      const rows=qs("#audit-rows");
      if(reset){auditOffset=0;rows.innerHTML='<tr><td colspan="6"><div class="skeleton-row"></div></td></tr>';}
      const {data,error:auditError}=await db.rpc("search_audit_logs",{search_text:qs("#audit-search").value.trim(),page_limit:100,page_offset:auditOffset});
      if(auditError){auditLoading=false;return fail(auditError);}
      if(reset)rows.innerHTML="";
      if(reset&&!data.length)rows.innerHTML='<tr><td colspan="6"><div class="empty-state">No matching audit records.</div></td></tr>';
      if(data.length)rows.insertAdjacentHTML("beforeend",data.map(row=>`<tr><td class="tabular-nums">${new Date(row.occurred_at).toLocaleString()}</td><td>${escapeHtml(row.actor_name||"Unknown user")}</td><td>${escapeHtml(row.target_name||row.target_type)}</td><td>${escapeHtml(row.field_changed)}</td><td><span class="audit-old">${escapeHtml(formatAuditValue(row.old_value))}</span><span class="audit-arrow">→</span><span class="audit-new">${escapeHtml(formatAuditValue(row.new_value))}</span></td><td>${escapeHtml(row.reason_note)}</td></tr>`).join(""));
      auditOffset+=data.length;
      qs("#audit-more").hidden=data.length<100;
      auditLoading=false;
    }
    let auditDebounce;
    qs("#audit-search").oninput=()=>{clearTimeout(auditDebounce);auditDebounce=setTimeout(()=>loadAudit(true),250);};
    qs("#audit-more").onclick=()=>loadAudit(false);
    await loadAudit(true);
    output.querySelectorAll("[data-save-host-info]").forEach(button => button.onclick = async () => {
      const row = button.closest("[data-host-flight]");
      const reason = qs("[data-host-info-reason]", row).value.trim();
      if (!reason) return showMessage(qs("#staff-message"), "Reason is required.", true);
      const { error: saveError } = await db.rpc("set_flight_host_info", {
        target_flight: row.dataset.hostFlight,
        new_host_info: qs("[data-host-info]", row).value,
        reason
      });
      if (saveError) return fail(saveError);
      success("Public flight information updated.");
      renderSettings();
    });
    qs("#save-settings").onclick=async()=>{
      const reason=qs("#settings-reason").value.trim();if(!reason)return showMessage(qs("#staff-message"),"Reason is required.",true);
      for(const field of output.querySelectorAll("[data-setting]")){
        let value;try{value=JSON.parse(field.value);}catch{return showMessage(qs("#staff-message"),`Invalid JSON for ${field.dataset.setting}.`,true);}
        const rpcName=["passenger_miles_per_flight","passenger_miles_badges","passenger_miles_shop"].includes(field.dataset.setting)
          ? "set_passenger_miles_setting" : "set_system_setting";
        const {error:e}=await db.rpc(rpcName,{setting_name:field.dataset.setting,setting_value:value,reason});
        if(e)return fail(e);
      }success("Settings saved.");
    };
    qs("#manual-sync").onclick=async()=>{const {error:e}=await db.rpc("sync_discord_roles");if(e)return fail(e);success("Role sync queued for all portal users.");};
  }
  await render(tabs[0].key);
});
