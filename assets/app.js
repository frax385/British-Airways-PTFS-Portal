const { createClient } = window.supabase;
const config = window.BA_CONFIG;
const db = createClient(config.supabaseUrl, config.supabaseAnonKey);
const siteBase = new URL("../", document.currentScript.src).href;
const THEME_STORAGE_KEY = "ba-ptfs-theme";
let activeTheme = localStorage.getItem(THEME_STORAGE_KEY) === "dark" ? "dark" : "light";
document.documentElement.dataset.theme = activeTheme;

const APPLICATIONS = [
  "Pilot", "Air Traffic Control (ATC)", "Ground Operations", "Flight Attendant",
  "Escort Pilot", "Coast Guard", "Boarding Agent"
];
const VC_TERMINATION_ANSWER = "No - immediate application termination";
const SHARED_APPLICATION_REQUIREMENTS = [
  { key: "disclaimer_agreed", label: "I have read the disclaimer above and I agree." },
  { key: "age_13_plus", label: "I am 13 years old or older." },
  { key: "game_experience_4h", label: "I have at least 4 hours of experience in-game." },
  { key: "can_join_discord_vc", label: "I can join the Discord voice chat." },
  { key: "no_ai_generated_content", label: "I understand that using AI-generated content is grounds for immediate termination and a permanent ban from the server." }
];
const QUESTIONS = {
  "Pilot": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 300, note: "300 or more minutes are required. Please answer truthfully." },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the A380 game pass?", type: "radio", options: ["Yes", "No", "No, but I can buy it if needed."] },
    { question: "Do you have the Private Jets game pass?", type: "radio", options: ["Yes", "No", "No, but I can buy it if needed."] },
    { question: "Please tell us what you know about being a pilot, and provide examples of professional air traffic control-pilot conversations.", type: "textarea" }
  ],
  "Air Traffic Control (ATC)": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 0 },
    { question: "Do you have an active ATC24 license or are you verified there?", type: "radio", options: ["Yes", "No"] },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the ATC game pass?", type: "radio", options: ["Yes", "No"], disqualifyingAnswer: "No" },
    { question: "Please tell us what you know about being an ATC controller, and provide examples of professional air traffic control-pilot conversations.", type: "textarea" }
  ],
  "Ground Operations": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 0 },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the Fire Truck game pass?", type: "radio", options: ["Yes", "No", "No, but I can get it if needed."] },
    { question: "Please tell us what you know about being a ground operator, and give examples of what you do on every flight.", type: "textarea" }
  ],
  "Flight Attendant": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 0 },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the Outfits game pass?", type: "radio", options: ["Yes", "No"], disqualifyingAnswer: "No" },
    { question: "Please tell us what you know about being a flight attendant, and give examples of what you do on every flight.", type: "textarea" }
  ],
  "Escort Pilot": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 0 },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the Outfits game pass?", type: "radio", options: ["Yes", "No"] },
    { question: "Do you have the F-16 game pass?", type: "radio", options: ["Yes", "No", "No, but I can get it if needed."] },
    { question: "Please tell us what you know about being an escort pilot, what you do on every flight, and how well you can follow aircraft.", type: "textarea" }
  ],
  "Coast Guard": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 200, note: "200 or more minutes are required. Please answer truthfully." },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the Outfits game pass?", type: "radio", options: ["Yes", "No"], disqualifyingAnswer: "No" },
    { question: "Do you have the Coast Guard game pass?", type: "radio", options: ["Yes", "No"], disqualifyingAnswer: "No" },
    { question: "Please tell us what you know about being a Coast Guard pilot, and give examples of what you do on every flight.", type: "textarea" }
  ],
  "Boarding Agent": [
    { question: "Please tell us something about yourself, why you want to work for us, and whether you have previous airline experience.", type: "textarea" },
    { question: "How active will you be in our server from 1 to 10?", type: "scale" },
    { question: "How many minutes do you have in-game?", type: "number", min: 0 },
    { question: "Can you join voice chat (VC)?", type: "radio", options: ["Yes", VC_TERMINATION_ANSWER], disqualifyingAnswer: VC_TERMINATION_ANSWER },
    { question: "Do you have the Outfits game pass?", type: "radio", options: ["Yes", "No"], disqualifyingAnswer: "No" },
    { question: "Please tell us what you know about being a boarding agent, and give examples of what you do on every flight.", type: "textarea" }
  ]
};
window.BA_APPLICATIONS = APPLICATIONS;
window.BA_QUESTIONS = QUESTIONS;
window.BA_SHARED_APPLICATION_REQUIREMENTS = SHARED_APPLICATION_REQUIREMENTS;

const qs = (selector, root = document) => root.querySelector(selector);
const qsa = (selector, root = document) => [...root.querySelectorAll(selector)];
const escapeHtml = (value = "") => String(value).replace(/[&<>"']/g, ch => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
}[ch]));
const money = amount => `£${Number(amount || 0).toLocaleString("en-GB")}`;
const showMessage = (node, text, isError = false) => {
  if (!node) return;
  node.textContent = text;
  node.className = `notice${isError ? " error" : ""}`;
};

function updateThemeButton(button) {
  const dark = activeTheme === "dark";
  button.textContent = dark ? "Light mode" : "Dark mode";
  button.setAttribute("aria-label", dark ? "Switch to light mode" : "Switch to dark mode");
  button.setAttribute("aria-pressed", String(dark));
}

function installThemeToggle() {
  const button = qs("#theme-toggle");
  if (!button) return;
  button.addEventListener("click", () => {
    activeTheme = activeTheme === "dark" ? "light" : "dark";
    document.documentElement.dataset.theme = activeTheme;
    localStorage.setItem(THEME_STORAGE_KEY, activeTheme);
    updateThemeButton(button);
  });
  updateThemeButton(button);
}

async function getSession() {
  const { data, error } = await db.auth.getSession();
  if (error) throw error;
  return data.session;
}

async function getProfile() {
  const session = await getSession();
  if (!session) return null;
  const { data, error } = await db.from("users")
    .select("*, ranks(display_name,rank_key,hourly_robux_rate)")
    .eq("id", session.user.id).single();
  if (error) throw error;
  return data;
}

async function signIn() {
  const { error } = await db.auth.signInWithOAuth({
    provider: "discord",
    options: { redirectTo: window.location.origin + window.location.pathname }
  });
  if (error) throw error;
}

async function signOut() {
  const { error } = await db.auth.signOut();
  if (error) throw error;
  window.location.reload();
}

async function hasTier(tier) {
  const session = await getSession();
  if (!session) return false;
  const { data, error } = await db.rpc("current_user_has_tier", { required_tier: tier });
  if (error) throw error;
  return Boolean(data);
}

async function isEmployee() {
  const session = await getSession();
  if (!session) return false;
  const { data, error } = await db.rpc("current_user_is_employee");
  if (error) throw error;
  return Boolean(data);
}

async function refreshHeader() {
  const session = await getSession();
  const login = qs("#login-button");
  if (!login) return;
  if (!session) {
    login.textContent = "Login with Discord";
    login.onclick = () => signIn().catch(err => showMessage(qs("#global-message"), err.message, true));
    return;
  }
  let profile;
  try { profile = await getProfile(); }
  catch (err) { showMessage(qs("#global-message"), err.message, true); return; }
  const name = session.user.user_metadata?.full_name || session.user.user_metadata?.name || profile?.discord_display_name || "My account";
  const avatar = session.user.user_metadata?.avatar_url || profile?.discord_avatar_url;
  login.innerHTML = `${avatar ? `<img class="avatar" src="${escapeHtml(avatar)}" alt="">` : ""}${escapeHtml(name)}`;
  login.onclick = () => { window.location.href = `${siteBase}profile/`; };
  const [employee, staff, ownerResult] = await Promise.all([
    isEmployee(),
    hasTier(1),
    db.rpc("current_user_is_portal_owner")
  ]);
  if (ownerResult.error) throw ownerResult.error;
  const employeeLink = qs("#employee-link");
  const staffLink = qs("#staff-link");
  if (employeeLink) employeeLink.hidden = !employee;
  if (staffLink) staffLink.hidden = !staff && ownerResult.data !== true;
  let ownerLink = qs("#owner-link");
  if (ownerResult.data === true) {
    if (!ownerLink) {
      ownerLink = document.createElement("a");
      ownerLink.id = "owner-link";
      ownerLink.href = `${siteBase}owner/`;
      ownerLink.textContent = "Owner Tools";
      qs(".nav")?.insertBefore(ownerLink, login);
    }
  } else {
    ownerLink?.remove();
  }
  if (profile && !profile.roblox_username && !window.location.pathname.includes("/profile/")) {
    let prompt = qs("#roblox-prompt");
    if (!prompt) {
      prompt = document.createElement("div");
      prompt.id = "roblox-prompt";
      prompt.className = "roblox-prompt";
      qs("main")?.prepend(prompt);
    }
    if (prompt) {
      prompt.innerHTML = `Finish setting up your account: <a href="${siteBase}profile/">add your Roblox username</a>.`;
      prompt.hidden = false;
    }
  }
}

async function loadFlights() {
  const list = qs("#flight-list");
  if (!list) return;
  const { data, error } = await db.from("flights")
    .select("id,flight_number,route_code,origin,destination,aircraft,aircraft_arrival_time,escorts,pilots,atc,ground_ops,cabin_crew,coast_guards,airport_workers,departure_at,flight_date,display_time,gate,boarding_begins,boarding_ends,status,host_info")
    .in("status", ["Scheduled", "Boarding", "Departing", "In Air", "Landed", "Canceled"])
    .order("departure_at", { ascending: true });
  if (error) throw error;
  list.innerHTML = data.length ? data.map((flight, index) => `
    <button class="flight-item${index === 0 ? " selected" : ""}" data-flight="${flight.id}" aria-pressed="${index === 0}">
      <span class="flight-item-top"><strong class="flight-number">${escapeHtml(flight.flight_number)}</strong><span class="status-pill status-${flight.status.toLowerCase().replace(/\s+/g, "-")}">${escapeHtml(flight.status)}</span></span>
      <span class="flight-route">${escapeHtml(flight.origin)} <span aria-hidden="true">→</span> ${escapeHtml(flight.destination)}</span>
      <span class="flight-meta"><span class="aircraft-tag">${escapeHtml(flight.aircraft)}</span><time class="tabular-nums" datetime="${escapeHtml(flight.departure_at)}">${new Date(flight.departure_at).toLocaleString()}</time></span>
    </button>`).join("") : '<div class="empty-state"><strong>No flights scheduled right now</strong>Check back soon for upcoming departures.</div>';
  qsa("[data-flight]", list).forEach(button => button.addEventListener("click", () => {
    qsa(".flight-item", list).forEach(item => { item.classList.remove("selected"); item.setAttribute("aria-pressed", "false"); });
    button.classList.add("selected");
    button.setAttribute("aria-pressed", "true");
    renderFlight(data.find(flight => flight.id === button.dataset.flight));
  }));
  if (data[0]) await renderFlight(data[0]);
}

async function renderFlight(flight) {
  const panel = qs("#flight-detail");
  if (!panel) return;
  const { data: summary, error } = await db.rpc("public_flight_summary", { target_flight: flight.id });
  if (error) throw error;
  const statusClass = flight.status.toLowerCase().replace(/\s+/g, "-");
  const liveStatus = ["Boarding", "Departing", "In Air"].includes(flight.status) ? " live" : "";
  const hostInfo = flight.host_info?.trim();
  const classAvailability = summary?.class_availability || {};
  const flightClasses = ["Economy", "Premium Economy", "Business", "First Class"];
  const availableClasses = flightClasses.filter(name => classAvailability[name] === true);
  const passengerCount = Number(summary?.passenger_count || 0);
  const passengerCapacity = Number(summary?.passenger_capacity || 0);
  const flightFull = passengerCapacity > 0 && passengerCount >= passengerCapacity;
  const crew = [
    ["Escorts", flight.escorts], ["Pilots", flight.pilots], ["ATC", flight.atc],
    ["Ground Ops", flight.ground_ops], ["Cabin Crew", flight.cabin_crew],
    ["Coast Guards", flight.coast_guards], ["Airport Workers", flight.airport_workers]
  ].filter(([, value]) => value?.trim());
  const operations = [
    ["Route code", flight.route_code], ["Flight date", flight.flight_date],
    ["Departure time", flight.display_time], ["Plane arrival", flight.aircraft_arrival_time], ["Gate", flight.gate],
    ["Boarding", [flight.boarding_begins, flight.boarding_ends].filter(Boolean).join(" – ")]
  ].filter(([, value]) => value?.trim());
  panel.innerHTML = `
    <div class="flight-detail-top"><div><p class="eyebrow">Flight details</p>
    <h2>${escapeHtml(flight.flight_number)}</h2><p class="flight-detail-route">${escapeHtml(flight.origin)} <span aria-hidden="true">→</span> ${escapeHtml(flight.destination)}</p></div>
    <span class="status-pill status-${statusClass}${liveStatus}">${escapeHtml(flight.status)}</span></div>
    <div class="flight-detail-grid">
      <div class="detail-cell"><span class="detail-label">Aircraft</span><span class="detail-value">${escapeHtml(flight.aircraft)}</span></div>
      <div class="detail-cell"><span class="detail-label">Departure</span><time class="detail-value tabular-nums" datetime="${escapeHtml(flight.departure_at)}">${new Date(flight.departure_at).toLocaleString()}</time></div>
      <div class="detail-cell"><span class="detail-label">Seats booked</span><span class="detail-value numeric">${passengerCount} / ${passengerCapacity}</span></div>
      <div class="detail-cell"><span class="detail-label">Cabins offered</span><span class="detail-value">${availableClasses.length} ${availableClasses.length === 1 ? "class" : "classes"}</span></div>
    </div>
    ${operations.length ? `<div class="flight-operations-grid">${operations.map(([label,value]) => `<div><span>${escapeHtml(label)}</span><strong>${escapeHtml(value)}</strong></div>`).join("")}</div>` : ""}
    ${crew.length ? `<section class="crew-assignments"><h3>Flight crew & operations</h3><div class="crew-assignment-grid">${crew.map(([label,value]) => `<div><span>${escapeHtml(label)}</span><strong>${escapeHtml(value)}</strong></div>`).join("")}</div></section>` : ""}
    <div class="class-grid">${flightClasses.map(name =>
      `<span class="${classAvailability[name] ? "class-available" : "class-unavailable"}"><strong>${escapeHtml(name)}</strong><br>${classAvailability[name] ? "Available on this aircraft" : "Not offered"}</span>`).join("")}</div>
    ${hostInfo ? `<aside class="flight-host-info"><strong>Flight information</strong><p>${escapeHtml(hostInfo)}</p></aside>` : ""}
    <div class="booking-actions"><div class="field"><label for="booking-class">Choose your cabin</label><select id="booking-class" ${availableClasses.length ? "" : "disabled"}>${availableClasses.map(name => `<option>${escapeHtml(name)}</option>`).join("") || '<option>No cabins available</option>'}</select></div>
      <button class="button primary book-button" id="book-flight" ${["Scheduled","Boarding"].includes(flight.status) && availableClasses.length && !flightFull ? "" : "disabled"}>${flightFull ? "Flight full" : "Book Flight"}</button></div>
    <p class="muted booking-note">A valid, unused ticket for the selected cabin is required. <a href="${siteBase}store/">Visit the Store</a></p>`;
  qs("#book-flight", panel)?.addEventListener("click", () => bookFlight(flight.id));
}

async function bookFlight(flightId) {
  const message = qs("#flight-message");
  if (!await getSession()) return showMessage(message, "Sign in with Discord to book.", true);
  const className = qs("#booking-class")?.value || "Economy";
  const { data: booking, error } = await db.rpc("book_flight", { target_flight: flightId, requested_class: className });
  if (error) {
    const text = error.message.toLowerCase().includes("ticket") || error.message.toLowerCase().includes("unlock")
      ? `${error.message}. Visit the Store to unlock this class and buy a valid ticket.`
      : error.message;
    return showMessage(message, text, true);
  }
  const pass = Array.isArray(booking) ? booking[0] : booking;
  const passDetails = pass?.seat_number && pass?.boarding_code
    ? ` Seat ${pass.seat_number} · Boarding code ${pass.boarding_code}.`
    : "";
  showMessage(message, `Booking confirmed.${passDetails} Your boarding pass is in your profile.`);
  await loadFlights();
}

async function boot() {
  installThemeToggle();
  if (!config.supabaseUrl.startsWith("https://") || config.supabaseAnonKey.includes("YOUR_")) {
    showMessage(qs("#global-message"), "Configure your Supabase URL and anon key in assets/config.js.", true);
    if (qs("#flight-list")) qs("#flight-list").innerHTML = '<div class="empty-state"><strong>Flight schedule unavailable</strong>Connect this portal to Supabase to load live departures.</div>';
    if (qs("#flight-detail")) qs("#flight-detail").innerHTML = '<div class="empty-state"><strong>Flight details will appear here</strong>Select a scheduled flight once the portal is connected.</div>';
  } else {
    await refreshHeader();
    await loadFlights();
    db.auth.onAuthStateChange(() => refreshHeader().catch(err => showMessage(qs("#global-message"), err.message, true)));
  }
  qsa("[data-signout]").forEach(button => button.addEventListener("click", () => signOut().catch(err => showMessage(qs("#global-message"), err.message, true))));
}

window.BA = { db, qs, qsa, escapeHtml, money, showMessage, getSession, getProfile, signIn, signOut, hasTier, isEmployee, refreshHeader, APPLICATIONS, QUESTIONS, SHARED_APPLICATION_REQUIREMENTS, boot };
document.addEventListener("DOMContentLoaded", () => boot().catch(err => showMessage(qs("#global-message"), err.message, true)));
