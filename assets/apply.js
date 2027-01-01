document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession, APPLICATIONS, QUESTIONS, SHARED_APPLICATION_REQUIREMENTS } = window.BA;
  const session = await getSession();
  const roleSelect = qs("#role");
  const roleCards = qs("#role-cards");
  const form = qs("#application-form");
  const closedRoles = new Set();
  let applicationRows = [];

  roleSelect.innerHTML = APPLICATIONS.map(role => `<option>${escapeHtml(role)}</option>`).join("");
  const applicationSettingKeys = APPLICATIONS.map(role => `application_open_${role}`);
  const { data: applicationSettings, error: settingsError } = await db.from("system_settings")
    .select("setting_key,setting_value").in("setting_key", applicationSettingKeys);
  if (settingsError) {
    showMessage(qs("#global-message"), settingsError.message, true);
    return;
  }
  for (const setting of applicationSettings) {
    if (setting.setting_value !== true) {
      closedRoles.add(setting.setting_key.slice("application_open_".length));
    }
  }
  for (const option of roleSelect.options) {
    option.disabled = closedRoles.has(option.value);
  }
  qs("#shared-requirements").innerHTML = `<legend>I agree and I meet all requirements to work for British Airways PTFS.</legend>
    <div class="agreement-list">${SHARED_APPLICATION_REQUIREMENTS.map(item => `<label class="agreement-item">
      <input type="checkbox" name="shared_${escapeHtml(item.key)}" value="true" required>
      <span>${escapeHtml(item.label)}</span>
    </label>`).join("")}</div>`;
  function cooldownText(timestamp) {
    const remaining = Math.max(0, new Date(timestamp).getTime() - Date.now());
    const seconds = Math.floor(remaining / 1000);
    const days = Math.floor(seconds / 86400);
    const hours = Math.floor(seconds % 86400 / 3600);
    const minutes = Math.floor(seconds % 3600 / 60);
    const rest = seconds % 60;
    return `${days}d ${String(hours).padStart(2, "0")}:${String(minutes).padStart(2, "0")}:${String(rest).padStart(2, "0")}`;
  }
  function roleState(role) {
    if (closedRoles.has(role)) return { label: "Closed", className: "status-closed", disabled: true };
    const own = applicationRows.filter(item => item.application_role === role);
    if (own.some(item => item.status === "Pending" || item.status === "Interview")) {
      return { label: "In review", className: "status-review", disabled: true };
    }
    const cooldown = own.filter(item => item.status === "Denied" && item.reapply_after)
      .map(item => new Date(item.reapply_after).getTime()).filter(time => time > Date.now()).sort((a, b) => b - a)[0];
    if (cooldown) return { label: `Reapply in ${cooldownText(cooldown)}`, className: "status-cooldown", disabled: true, until: cooldown };
    const accepted = own.some(item => item.status === "Accepted");
    return { label: accepted ? "Accepted · Reapply" : "Open", className: accepted ? "status-accepted" : "status-open", disabled: false };
  }
  function renderRoleCards() {
    roleCards.innerHTML = APPLICATIONS.map(role => {
      const state = roleState(role);
      return `<button type="button" class="application-role-card${roleSelect.value === role ? " selected" : ""}" data-role-card="${escapeHtml(role)}" aria-pressed="${roleSelect.value === role}" ${state.disabled ? "disabled" : ""} ${state.until ? `data-reapply-until="${state.until}"` : ""}>
        <span class="application-role-name">${escapeHtml(role)}</span>
        <span class="application-role-meta"><span class="badge ${state.className}" data-role-state>${escapeHtml(state.label)}</span></span>
      </button>`;
    }).join("");
  }
  function renderQuestions() {
    const role = roleSelect.value;
    qs("#questions").innerHTML = QUESTIONS[role].map((item, index) => {
      const name = `question_${index + 1}`;
      const label = escapeHtml(item.question);
      let control;
      if (item.type === "textarea") {
        control = `<textarea id="answer-${index}" name="${name}" minlength="301" data-minimum-length="301" required></textarea>`;
      } else if (item.type === "number") {
        control = `<input id="answer-${index}" name="${name}" type="number" min="${item.min}" step="1" required>`;
      } else if (item.type === "scale") {
        control = `<select id="answer-${index}" name="${name}" required><option value="" selected disabled>Choose a rating from 1 to 10</option>
          ${Array.from({ length: 10 }, (_, rating) => `<option value="${rating + 1}">${rating + 1}${rating === 0 ? " - Not active" : rating === 9 ? " - Always active" : ""}</option>`).join("")}
        </select>`;
      } else {
        control = `<div class="choice-list">${item.options.map((option, optionIndex) => `<label class="choice-option">
          <input type="radio" id="answer-${index}-${optionIndex}" name="${name}" value="${escapeHtml(option)}"${optionIndex === 0 ? " required" : ""}>
          <span>${escapeHtml(option)}</span>
        </label>`).join("")}</div>`;
      }
      const help = item.type === "textarea"
        ? `<small class="field-help"><span data-character-count="answer-${index}">0</span> / 301 non-whitespace characters minimum</small>`
        : item.note ? `<small class="field-help">${escapeHtml(item.note)}</small>` : "";
      const question = item.type === "radio"
        ? `<fieldset class="question-card choice-field"><legend>${label}</legend>${control}${help}</fieldset>`
        : `<div class="field question-card"><label for="answer-${index}">${label}</label>${control}${help}</div>`;
      return question;
    }).join("");
    refreshEligibility();
  }
  function getDisqualification() {
    return QUESTIONS[roleSelect.value].some((item, index) =>
      item.disqualifyingAnswer &&
      qs(`[name="question_${index + 1}"]:checked`, form)?.value === item.disqualifyingAnswer
    );
  }
  function refreshEligibility() {
    const disqualified = getDisqualification();
    const closed = closedRoles.has(roleSelect.value);
    const submit = qs("#submit-application");
    const message = qs("#eligibility-message");
    submit.disabled = !session || disqualified || closed;
    if (disqualified) {
      showMessage(message, "This answer results in immediate application termination, so this application cannot be submitted.", true);
    } else if (closed) {
      showMessage(message, "This application is currently closed.", true);
    } else {
      message.textContent = "";
      message.className = "notice";
    }
  }
  function selectRole(role) {
    roleSelect.value = role;
    form.hidden = false;
    renderQuestions();
    renderRoleCards();
  }
  roleCards.addEventListener("click", event => {
    const card = event.target.closest("[data-role-card]");
    if (card && !card.disabled) selectRole(card.dataset.roleCard);
  });
  roleSelect.addEventListener("change", () => {
    renderQuestions();
    renderRoleCards();
  });
  form.addEventListener("change", refreshEligibility);
  form.addEventListener("input", event => {
    if (!event.target.matches("textarea[data-minimum-length]")) return;
    const counter = qs(`[data-character-count="${event.target.id}"]`, form);
    const meaningfulLength = event.target.value.trim().length;
    if (counter) counter.textContent = String(meaningfulLength);
    event.target.setCustomValidity(
      meaningfulLength < 301 ? "Please enter at least 301 non-whitespace characters." : ""
    );
  });
  renderRoleCards();

  if (!session) {
    showMessage(qs("#global-message"), "Login with Discord to submit an application.", true);
  }

  async function loadApplications() {
    if (!session) return;
    const { data, error } = await db.from("applications").select("application_role,status,submitted_at,reviewer_notes,reapply_after").eq("user_id", session.user.id).order("submitted_at", { ascending: false });
    if (error) return showMessage(qs("#global-message"), error.message, true);
    applicationRows = data;
    renderRoleCards();
    qs("#application-list").innerHTML = data.length ? data.map(item => `<article class="card application-history-card">
      <div class="history-heading"><div><p class="eyebrow">${escapeHtml(item.application_role)}</p><span class="status-pill status-${item.status.toLowerCase()}">${escapeHtml(item.status)}</span></div>
        <time class="muted tabular-nums" datetime="${escapeHtml(item.submitted_at)}">${new Date(item.submitted_at).toLocaleDateString()}</time></div>
      ${item.reviewer_notes ? `<p class="history-note">${escapeHtml(item.reviewer_notes)}</p>` : ""}
      ${item.reapply_after && item.status === "Denied" && new Date(item.reapply_after).getTime() > Date.now() ? `<small>Reapply available in <span class="tabular-nums">${cooldownText(item.reapply_after)}</span></small>` : ""}
    </article>`).join("") : '<div class="card empty-state application-empty"><strong>No applications yet</strong>Your submitted applications and review notes will appear here.</div>';
  }
  await loadApplications();

  form.addEventListener("submit", async event => {
    event.preventDefault();
    if (!session) return showMessage(qs("#apply-message"), "Login with Discord to submit an application.", true);
    form.querySelectorAll("textarea[data-minimum-length]").forEach(field => {
      field.setCustomValidity(
        field.value.trim().length < 301 ? "Please enter at least 301 non-whitespace characters." : ""
      );
    });
    if (!form.reportValidity()) return;
    if (getDisqualification() || closedRoles.has(roleSelect.value)) return refreshEligibility();
    const answers = {};
    for (const requirement of SHARED_APPLICATION_REQUIREMENTS) {
      answers[requirement.key] = qs(`[name="shared_${requirement.key}"]`, form).checked;
    }
    for (const [index, item] of QUESTIONS[roleSelect.value].entries()) {
      const field = item.type === "radio"
        ? qs(`[name="question_${index + 1}"]:checked`, form)
        : qs(`[name="question_${index + 1}"]`, form);
      answers[`question_${index + 1}`] = item.type === "number" ? Number(field.value) : field.value.trim();
    }
    const { error } = await db.rpc("submit_application", { role_name: roleSelect.value, answer_data: answers });
    if (error?.message.toLowerCase().includes("applications are currently closed")) {
      closedRoles.add(roleSelect.value);
      renderRoleCards();
      refreshEligibility();
    }
    showMessage(qs("#apply-message"), error ? error.message : "Application submitted.", Boolean(error));
    if (!error) await loadApplications();
  });
  setInterval(() => {
    roleCards.querySelectorAll("[data-reapply-until]").forEach(card => {
      const until = Number(card.dataset.reapplyUntil);
      const badge = qs("[data-role-state]", card);
      const remaining = until - Date.now();
      if (remaining <= 0) {
        card.disabled = false;
        delete card.dataset.reapplyUntil;
        badge.className = "badge status-open";
        badge.textContent = "Open";
      } else {
        badge.textContent = `Reapply in ${cooldownText(until)}`;
      }
    });
  }, 1000);
});
