document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, money, showMessage, getSession } = window.BA;
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Login with Discord to purchase and view inventory.", true);
    ["#unlocks", "#tickets-for-sale", "#charters", "#vip"].forEach(selector => {
      qs(selector).innerHTML = '<div class="card empty-state"><strong>Sign in to browse the store</strong>Your balance and available items will appear here.</div>';
    });
    qs("#inventory").innerHTML = '<tr><td colspan="5"><div class="empty-state">Sign in to view your tickets.</div></td></tr>';
    return;
  }
  const [userResult, settingsResult, unlockResult, inventoryResult, vipResult] = await Promise.all([
    db.from("users").select("wallet_balance").eq("id", session.user.id).single(),
    db.from("system_settings").select("setting_key,setting_value").in("setting_key", ["class_unlock_prices","ticket_prices","charter_tickets","vip_membership"]),
    db.from("class_unlocks").select("class_name").eq("user_id", session.user.id),
    db.from("ticket_inventory").select("id,ticket_name,ticket_kind,expires_at,used_at").eq("user_id", session.user.id).order("purchased_at", { ascending: false }),
    db.from("vip_memberships").select("id,purchased_at,expires_at,last_claim_at,total_earned").eq("user_id", session.user.id).order("purchased_at", { ascending: false })
  ]);
  const failed = [userResult, settingsResult, unlockResult, inventoryResult, vipResult].find(result => result.error);
  if (failed) return showMessage(qs("#global-message"), failed.error.message, true);
  const settings = Object.fromEntries(settingsResult.data.map(item => [item.setting_key, item.setting_value]));
  qs("#wallet").innerHTML = `Wallet balance <strong class="wallet-amount tabular-nums">${money(userResult.data.wallet_balance)}</strong>`;
  const productDescription = (name, kind) => {
    if (kind === "ticket") return "Use one ticket to book a flight in this cabin. It expires after 7 days if unused.";
    if (kind === "charter") return `Use one charter ticket to request a flight on the ${name}. It expires after 14 days if unused.`;
    const descriptions = {
      "Economy": "Basic cabin access. Unlocks the ability to buy Economy tickets.",
      "Premium Economy": "More legroom and upgraded service. Unlocks Premium Economy tickets.",
      "Business": "Premium cabin access. Unlocks Business tickets.",
      "Private Jet Exclusive": "Unlocks the ability to buy private-jet charter tickets.",
      "First Class": "Luxury cabin access. Unlocks First Class tickets."
    };
    return descriptions[name] || "";
  };
  const unlocked = new Set(unlockResult.data.map(item => item.class_name));
  const items = (selector, values, kind, existing = new Set()) => {
    qs(selector).innerHTML = Object.entries(values).map(([name, price]) => {
      const owned = kind === "unlock" && existing.has(name);
      const needsUnlock = kind === "ticket" && !existing.has(name)
        || kind === "charter" && !existing.has("Private Jet Exclusive");
      const buttonText = owned ? "Owned" : needsUnlock ? "Unlock class first" : "Purchase";
      return `<article class="card stack interactive-card product-card">
        <div><p class="eyebrow">${kind === "unlock" ? "One-time unlock" : kind === "ticket" ? "7-day ticket" : "14-day charter"}</p><h3>${escapeHtml(name)}</h3><p class="muted product-description">${escapeHtml(productDescription(name, kind))}</p><p class="product-price tabular-nums">${price === null ? "Coming soon" : money(price)}</p></div>
        <button class="button primary" data-name="${escapeHtml(name)}" data-kind="${kind}" ${price === null || owned || needsUnlock ? "disabled" : ""}>${buttonText}</button>
      </article>`;
    }).join("");
  };
  items("#unlocks", settings.class_unlock_prices || {}, "unlock", unlocked);
  items("#tickets-for-sale", settings.ticket_prices || {}, "ticket", unlocked);
  items("#charters", settings.charter_tickets || {}, "charter", unlocked);
  const vipSettings = settings.vip_membership || { price: 100000, duration_days: 30, reward_amount: 2500, reward_interval_hours: 2, reward_cap: 900000 };
  const activeVip = vipResult.data.find(item => new Date(item.expires_at).getTime() > Date.now());
  if (activeVip) {
    const vipCapReached = Number(activeVip.total_earned) >= Number(vipSettings.reward_cap);
    const nextVipClaim = activeVip.last_claim_at
      ? new Date(activeVip.last_claim_at).getTime() + Number(vipSettings.reward_interval_hours) * 3600000
      : 0;
    const vipClaimWaiting = nextVipClaim > Date.now();
    const vipClaimLabel = vipCapReached ? "Reward cap reached"
      : vipClaimWaiting ? `Available ${new Date(nextVipClaim).toLocaleString()}`
      : "Claim VIP reward";
    qs("#vip").innerHTML = `<article class="card stack interactive-card product-card vip-product-card">
      <div><p class="eyebrow">Membership active</p><h3>VIP Member Status</h3>
      <p class="muted">Claim ${money(vipSettings.reward_amount)} every ${Number(vipSettings.reward_interval_hours)} hours for ${Number(vipSettings.duration_days)} days, up to ${money(vipSettings.reward_cap)} total.</p>
      <p class="vip-membership-meta">Expires <strong class="tabular-nums">${new Date(activeVip.expires_at).toLocaleString()}</strong><br>
      Claimed <strong class="tabular-nums">${money(activeVip.total_earned)}</strong> of ${money(vipSettings.reward_cap)}</p></div>
      <button class="button primary" id="claim-vip" ${vipCapReached || vipClaimWaiting ? "disabled" : ""}>${escapeHtml(vipClaimLabel)}</button></article>`;
    qs("#claim-vip").onclick = async () => {
      const { data, error } = await db.rpc("claim_vip_reward");
      if (error) return showMessage(qs("#store-message"), error.message, true);
      if (!data.ok) {
        const nextClaim = data.retry_at ? ` Next claim: ${new Date(data.retry_at).toLocaleString()}.` : "";
        return showMessage(qs("#store-message"), `${data.message || "Reward is not available yet."}${nextClaim}`, true);
      }
      showMessage(qs("#store-message"), `VIP reward claimed: ${money(data.reward)}.`);
      window.location.reload();
    };
  } else {
    qs("#vip").innerHTML = `<article class="card stack interactive-card product-card vip-product-card">
      <div><p class="eyebrow">30-day membership</p><h3>VIP Member Status</h3>
      <p class="muted">Claim ${money(vipSettings.reward_amount)} every ${Number(vipSettings.reward_interval_hours)} hours for ${Number(vipSettings.duration_days)} days, up to ${money(vipSettings.reward_cap)} total.</p>
      <p class="product-price tabular-nums">${money(vipSettings.price)}</p></div>
      <button class="button primary" data-name="VIP Member Status" data-kind="vip">Purchase membership</button></article>`;
  }
  document.querySelectorAll("[data-kind]").forEach(button => button.addEventListener("click", async () => {
    const { error } = await db.rpc("purchase_store_item", { item_name: button.dataset.name, item_kind: button.dataset.kind });
    showMessage(qs("#store-message"), error ? error.message : "Purchase complete.", Boolean(error));
    if (!error) window.location.reload();
  }));
  qs("#inventory").innerHTML = inventoryResult.data.length ? inventoryResult.data.map(item => {
    const remaining = item.expires_at ? new Date(item.expires_at).getTime() - Date.now() : null;
    const countdown = remaining === null ? "No expiry" : remaining <= 0 ? "Expired" : `${Math.floor(remaining / 86400000)}d ${Math.floor(remaining % 86400000 / 3600000)}h`;
    return `<tr><td>${escapeHtml(item.ticket_name)}</td><td>${escapeHtml(item.ticket_kind)}</td><td>${item.expires_at ? new Date(item.expires_at).toLocaleString() : "—"}</td><td>${countdown}</td><td>${item.used_at ? "Used" : remaining !== null && remaining <= 0 ? "Expired" : item.ticket_kind === "charter" ? `<button class="button" data-request-jet="${item.id}">Request charter</button>` : "Available"}</td></tr>`;
  }).join("") : '<tr><td colspan="5">No tickets in inventory.</td></tr>';
  qs("#inventory").querySelectorAll("[data-request-jet]").forEach(button => button.addEventListener("click", async () => {
    const { error } = await db.rpc("request_private_jet", { ticket_id: button.dataset.requestJet });
    showMessage(qs("#store-message"), error ? error.message : "Charter request sent to Flight Hosts.", Boolean(error));
    if (!error) window.location.reload();
  }));
});
