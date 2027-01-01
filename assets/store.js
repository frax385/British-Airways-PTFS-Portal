document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, money, showMessage, getSession } = window.BA;
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Login with Discord to purchase and view inventory.", true);
    ["#unlocks", "#tickets-for-sale", "#charters", "#memberships", "#charter-requests"].forEach(selector => {
      qs(selector).innerHTML = '<div class="card empty-state"><strong>Sign in to browse the store</strong>Your balance and available items will appear here.</div>';
    });
    qs("#inventory").innerHTML = '<tr><td colspan="5"><div class="empty-state">Sign in to view your tickets.</div></td></tr>';
    return;
  }
  const [userResult, settingsResult, unlockResult, inventoryResult, membershipResult, charterRequestResult] = await Promise.all([
    db.from("users").select("wallet_balance").eq("id", session.user.id).single(),
    db.from("system_settings").select("setting_key,setting_value").in("setting_key", [
      "class_unlock_prices","ticket_prices","charter_tickets","ticket_expiry_days","charter_expiry_days","membership_tiers"
    ]),
    db.from("class_unlocks").select("class_name").eq("user_id", session.user.id),
    db.from("ticket_inventory").select("id,ticket_name,ticket_kind,expires_at,used_at,purchase_price").eq("user_id", session.user.id).order("purchased_at", { ascending: false }),
    db.from("vip_memberships").select("id,membership_tier,purchased_at,expires_at,last_claim_at,total_earned,last_weekly_ticket_at").eq("user_id", session.user.id).order("purchased_at", { ascending: false }),
    db.from("private_jet_requests").select("id,jet_name,status,requested_at").eq("user_id", session.user.id).order("requested_at", { ascending: false })
  ]);
  const failed = [userResult, settingsResult, unlockResult, inventoryResult, membershipResult, charterRequestResult].find(result => result.error);
  if (failed) return showMessage(qs("#global-message"), failed.error.message, true);
  const settings = Object.fromEntries(settingsResult.data.map(item => [item.setting_key, item.setting_value]));
  const membershipTiers = settings.membership_tiers || {};
  const tierNames = {
    frequent_flyer: "Frequent Flyer",
    executive_club: "Executive Club",
    vip_member_status: "VIP Member Status"
  };
  const tierOrder = ["frequent_flyer","executive_club","vip_member_status"];
  const activeMembership = membershipResult.data.find(item => new Date(item.expires_at).getTime() > Date.now());
  const activeTier = activeMembership?.membership_tier || null;
  const memberConfig = membershipTiers[activeTier] || {};
  const unlocked = new Set(unlockResult.data.map(item => item.class_name));
  qs("#wallet").innerHTML = `Wallet balance <strong class="wallet-amount tabular-nums">${money(userResult.data.wallet_balance)}</strong>`;
  const discountPrice = (price, percent) => Math.round(Number(price) * (100 - Number(percent || 0)) / 100);
  const itemDescription = (name, kind, expiryDays) => {
    if (kind === "ticket") return `Use one ticket to book a flight in this cabin. Expires after ${expiryDays} days if unused.`;
    if (kind === "charter") return `Use one charter ticket to request a flight on the ${name}. Expires after ${expiryDays} days if unused.`;
    const descriptions = {
      "Economy": "Basic cabin access. Unlocks the ability to buy Economy tickets.",
      "Premium Economy": "More legroom and upgraded service. Unlocks Premium Economy tickets.",
      "Business": "Premium cabin access. Unlocks Business tickets.",
      "Private Jet Exclusive": "Unlocks the ability to buy private-jet charter tickets.",
      "First Class": "Luxury cabin access. Unlocks First Class tickets."
    };
    return descriptions[name] || "";
  };
  const items = (selector, values, kind, existing = new Set()) => {
    const expiryDays = kind === "ticket"
      ? Number(memberConfig.class_ticket_expiry_days || settings.ticket_expiry_days || 7)
      : Number(memberConfig.charter_ticket_expiry_days || settings.charter_expiry_days || 14);
    const discount = kind === "ticket"
      ? Number(memberConfig.ticket_discount_percent || 0)
      : kind === "charter" ? Number(memberConfig.charter_discount_percent || 0) : 0;
    qs(selector).innerHTML = Object.entries(values).map(([name, basePrice]) => {
      const price = basePrice === null ? null : discountPrice(basePrice, discount);
      const owned = kind === "unlock" && existing.has(name);
      const needsUnlock = (kind === "ticket" && !existing.has(name))
        || (kind === "charter" && !existing.has("Private Jet Exclusive"));
      const buttonText = owned ? "Owned" : needsUnlock ? "Unlock class first" : "Purchase";
      const priceMarkup = price === null ? "Coming soon"
        : discount > 0 ? `<span class="original-price">${money(basePrice)}</span> <strong>${money(price)}</strong>`
        : money(price);
      return `<article class="card stack interactive-card product-card">
        <div><p class="eyebrow">${kind === "unlock" ? "One-time unlock" : kind === "ticket" ? `${expiryDays}-day ticket` : `${expiryDays}-day charter`}</p><h3>${escapeHtml(name)}</h3><p class="muted product-description">${escapeHtml(itemDescription(name, kind, expiryDays))}</p><p class="product-price tabular-nums">${priceMarkup}</p>${discount > 0 ? `<small class="muted">${discount}% membership saving</small>` : ""}</div>
        <button class="button primary" data-name="${escapeHtml(name)}" data-kind="${kind}" ${price === null || owned || needsUnlock ? "disabled" : ""}>${buttonText}</button>
      </article>`;
    }).join("");
  };
  items("#unlocks", settings.class_unlock_prices || {}, "unlock", unlocked);
  items("#tickets-for-sale", settings.ticket_prices || {}, "ticket", unlocked);
  items("#charters", settings.charter_tickets || {}, "charter", unlocked);

  const membershipBenefits = {
    frequent_flyer: tier => `${tier.ticket_discount_percent}% off class tickets · ${tier.class_ticket_expiry_days}-day class tickets · ${tier.work_daily_bonus_percent}% extra /work and /daily`,
    executive_club: tier => `${tier.ticket_discount_percent}% off class tickets · ${tier.charter_discount_percent}% off charters · priority boarding · one free Economy or Premium Economy ticket every ${tier.weekly_free_ticket_cooldown_days} days`,
    vip_member_status: tier => `${tier.ticket_discount_percent}% off class tickets · ${tier.charter_discount_percent}% off charters · ${tier.charter_ticket_expiry_days}-day charter tickets · £${Number(tier.reward_amount).toLocaleString("en-GB")} every ${tier.reward_interval_hours} hours (up to £${Number(tier.reward_cap).toLocaleString("en-GB")} per membership)`
  };
  const remainingMembershipDays = activeMembership
    ? Math.max(0, Math.ceil((new Date(activeMembership.expires_at).getTime() - Date.now()) / 86400000))
    : 0;
  const memberCards = tierOrder.map((tierKey, tierIndex) => {
    const tier = membershipTiers[tierKey] || {};
    const isActive = activeMembership?.membership_tier === tierKey;
    const blockedByActiveTier = activeTier && tierOrder.indexOf(activeTier) >= tierIndex;
    const action = isActive ? "Active membership"
      : blockedByActiveTier ? "Higher tier required"
      : activeTier ? "Upgrade membership" : "Purchase membership";
    let rewardControl = "";
    if (isActive && tierKey === "vip_member_status") {
      const cap = Number(tier.reward_cap || 0);
      const earned = Number(activeMembership.total_earned || 0);
      const nextClaim = activeMembership.last_claim_at
        ? new Date(activeMembership.last_claim_at).getTime() + Number(tier.reward_interval_hours || 4) * 3600000
        : 0;
      const waiting = nextClaim > Date.now();
      const label = earned >= cap ? "Payout cap reached"
        : waiting ? `Available ${new Date(nextClaim).toLocaleString()}`
        : "Claim VIP payout";
      rewardControl = `<p class="muted">This membership cycle: ${money(earned)} of ${money(cap)} claimed.</p><button class="button" data-claim-vip ${earned >= cap || waiting ? "disabled" : ""}>${escapeHtml(label)}</button>`;
    } else if (isActive && tierKey === "executive_club") {
      const nextClaim = activeMembership.last_weekly_ticket_at
        ? new Date(activeMembership.last_weekly_ticket_at).getTime() + Number(tier.weekly_free_ticket_cooldown_days || 7) * 86400000
        : 0;
      const waiting = nextClaim > Date.now();
      const ticketChoices = ["Economy","Premium Economy"].filter(name => unlocked.has(name));
      rewardControl = ticketChoices.length
        ? `<div class="field"><label>Weekly ticket class</label><select data-weekly-class>${ticketChoices.map(name => `<option>${escapeHtml(name)}</option>`).join("")}</select></div><button class="button" data-claim-weekly ${waiting ? "disabled" : ""}>${waiting ? `Free ticket available ${new Date(nextClaim).toLocaleString()}` : "Claim weekly free ticket"}</button>`
        : '<p class="muted">Unlock Economy or Premium Economy to choose your weekly ticket.</p>';
    }
    return `<article class="card stack interactive-card product-card membership-card">
      <div><p class="eyebrow">${isActive ? `<span class="status-pill status-open">Active · ${remainingMembershipDays} days left</span>` : "30-day membership"}</p>
        <h3>${escapeHtml(tierNames[tierKey])}</h3>
        <p class="muted product-description">${escapeHtml(membershipBenefits[tierKey]?.(tier) || "")}</p>
        <p class="product-price tabular-nums">${money(tier.price || 0)}</p>
        ${isActive ? `<p class="muted">Expires ${new Date(activeMembership.expires_at).toLocaleString()}</p>` : ""}
      </div>${rewardControl}
      <button class="button primary" data-name="${tierKey}" data-kind="membership" ${blockedByActiveTier ? "disabled" : ""}>${action}</button>
    </article>`;
  }).join("");
  qs("#memberships").innerHTML = memberCards;
  qs("#charter-requests").innerHTML = charterRequestResult.data.length
    ? charterRequestResult.data.map(request => `<article class="card flight-row">
        <div><strong>${escapeHtml(request.jet_name)}</strong><p class="muted">${escapeHtml(request.status)} · ${new Date(request.requested_at).toLocaleString()}</p></div>
        ${request.status === "Pending" ? `<button class="button" data-cancel-jet-request="${escapeHtml(request.id)}">Cancel · 25% refund</button>` : ""}
      </article>`).join("")
    : '<div class="card empty-state">No charter requests yet.</div>';

  document.querySelectorAll("[data-kind]").forEach(button => button.addEventListener("click", async () => {
    const { error } = await db.rpc("purchase_store_item", { item_name: button.dataset.name, item_kind: button.dataset.kind });
    showMessage(qs("#store-message"), error ? error.message : "Purchase complete.", Boolean(error));
    if (!error) window.location.reload();
  }));
  qs("[data-claim-vip]")?.addEventListener("click", async event => {
    const button = event.currentTarget;
    button.disabled = true;
    const { data, error } = await db.rpc("claim_vip_reward");
    if (error) return showMessage(qs("#store-message"), error.message, true);
    if (!data.ok) return showMessage(qs("#store-message"), data.message || "Payout is not available yet.", true);
    showMessage(qs("#store-message"), `VIP payout claimed: ${money(data.reward)}.`);
    window.location.reload();
  });
  qs("[data-claim-weekly]")?.addEventListener("click", async event => {
    event.currentTarget.disabled = true;
    const requestedClass = event.currentTarget.closest(".membership-card").querySelector("[data-weekly-class]")?.value;
    const { data, error } = await db.rpc("claim_executive_weekly_ticket", { requested_class: requestedClass });
    if (error) return showMessage(qs("#store-message"), error.message, true);
    if (!data.ok) return showMessage(qs("#store-message"), `Next ticket available ${new Date(data.retry_at).toLocaleString()}.`, true);
    showMessage(qs("#store-message"), `${data.ticket_name} ticket added to your inventory.`);
    window.location.reload();
  });
  const formatCountdown = expiresAt => {
    if (!expiresAt) return "No expiry";
    const remaining = new Date(expiresAt).getTime() - Date.now();
    return remaining <= 0 ? "Expired"
      : `${Math.floor(remaining / 86400000)}d ${Math.floor(remaining % 86400000 / 3600000)}h`;
  };
  qs("#inventory").innerHTML = inventoryResult.data.length ? inventoryResult.data.map(item => {
    const remaining = item.expires_at ? new Date(item.expires_at).getTime() - Date.now() : null;
    const canRefund = !item.used_at;
    const action = item.used_at ? "Used"
      : remaining !== null && remaining <= 0 ? "Expired"
      : item.ticket_kind === "charter" ? `<button class="button" data-request-jet="${item.id}">Request charter</button>`
      : "Available";
    return `<tr><td>${escapeHtml(item.ticket_name)}</td><td>${escapeHtml(item.ticket_kind)}</td><td>${item.expires_at ? new Date(item.expires_at).toLocaleString() : "—"}</td><td>${formatCountdown(item.expires_at)}</td><td>${action}${canRefund ? ` <button class="button" data-refund-ticket="${item.id}">Return · 25%</button>` : ""}</td></tr>`;
  }).join("") : '<tr><td colspan="5">No tickets in inventory.</td></tr>';
  qs("#inventory").querySelectorAll("[data-request-jet]").forEach(button => button.addEventListener("click", async () => {
    const { error } = await db.rpc("request_private_jet", { ticket_id: button.dataset.requestJet });
    showMessage(qs("#store-message"), error ? error.message : "Charter request sent to Flight Hosts.", Boolean(error));
    if (!error) window.location.reload();
  }));
  qs("#inventory").querySelectorAll("[data-refund-ticket]").forEach(button => button.addEventListener("click", async () => {
    if (!window.confirm("Return this unused ticket for a 25% refund? The ticket will be removed.")) return;
    button.disabled = true;
    const { data, error } = await db.rpc("refund_unused_ticket", { target_ticket: button.dataset.refundTicket });
    if (error) return showMessage(qs("#store-message"), error.message, true);
    showMessage(qs("#store-message"), `Ticket returned for ${money(data)}.`);
    window.location.reload();
  }));
  qs("#charter-requests").querySelectorAll("[data-cancel-jet-request]").forEach(button => button.addEventListener("click", async () => {
    if (!window.confirm("Cancel this pending charter request? You will receive a 25% ticket-price refund.")) return;
    button.disabled = true;
    const { data, error } = await db.rpc("cancel_my_jet_request", { request_id: button.dataset.cancelJetRequest });
    if (error) return showMessage(qs("#store-message"), error.message, true);
    showMessage(qs("#store-message"), `Charter request canceled. ${money(data)} was refunded.`);
    window.location.reload();
  }));
});
