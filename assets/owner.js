document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession } = window.BA;
  const content = qs("#owner-access");
  const category = qs("#owner-category");
  const recordsBody = qs("#owner-record-rows");
  const historyBody = qs("#owner-deletion-history");
  const dialog = qs("#owner-delete-dialog");
  let records = [];
  let offset = 0;
  let pendingRecord = null;
  let loading = false;
  const pageSize = 100;

  function showRows(rows) {
    recordsBody.innerHTML = rows.length ? rows.map((record, index) => `
      <tr><td><strong>${escapeHtml(record.label || record.record_type)}</strong><small>${escapeHtml(record.record_type)}</small></td>
      <td>${escapeHtml(record.details || "")}</td><td class="tabular-nums">${record.occurred_at ? new Date(record.occurred_at).toLocaleString() : "—"}</td>
      <td><button class="button danger" type="button" data-delete-record="${index}">Delete</button></td></tr>
    `).join("") : '<tr><td colspan="4"><div class="empty-state">No matching records.</div></td></tr>';
    recordsBody.querySelectorAll("[data-delete-record]").forEach(button => {
      button.onclick = () => openDeleteDialog(records[Number(button.dataset.deleteRecord)]);
    });
  }

  async function loadRecords(reset) {
    if (loading) return;
    loading = true;
    if (reset) {
      offset = 0;
      records = [];
      recordsBody.innerHTML = '<tr><td colspan="4"><div class="skeleton-row"></div></td></tr>';
    }
    let result;
    try {
      result = await db.rpc("get_owner_deletable_records", {
        category: category.value,
        search_text: qs("#owner-search").value.trim(),
        page_limit: pageSize,
        page_offset: offset
      });
    } catch (requestError) {
      loading = false;
      recordsBody.innerHTML = `<tr><td colspan="4">${escapeHtml(requestError?.message || String(requestError))}</td></tr>`;
      return;
    }
    loading = false;
    const { data, error } = result;
    if (error) {
      recordsBody.innerHTML = `<tr><td colspan="4">${escapeHtml(error.message)}</td></tr>`;
      return;
    }
    const page = data || [];
    records = reset ? page : records.concat(page);
    offset += page.length;
    showRows(records);
    qs("#owner-record-more").hidden = page.length < pageSize;
  }

  async function loadDeletionHistory() {
    let result;
    try {
      result = await db.rpc("get_owner_deletion_history", {
        page_limit: 100,
        page_offset: 0
      });
    } catch (requestError) {
      historyBody.innerHTML = `<tr><td colspan="4">${escapeHtml(requestError?.message || String(requestError))}</td></tr>`;
      return;
    }
    const { data, error } = result;
    if (error) {
      historyBody.innerHTML = `<tr><td colspan="4">${escapeHtml(error.message)}</td></tr>`;
      return;
    }
    historyBody.innerHTML = data?.length ? data.map(item => `
      <tr><td class="tabular-nums">${new Date(item.deleted_at).toLocaleString()}</td>
      <td>Owner</td>
      <td><strong>${escapeHtml(item.label || item.record_type)}</strong><small>${escapeHtml(item.record_type)}</small></td>
      <td>${escapeHtml(item.reason || "")}</td></tr>
    `).join("") : '<tr><td colspan="4"><div class="empty-state">No owner deletions recorded.</div></td></tr>';
  }

  function openDeleteDialog(record) {
    pendingRecord = record;
    qs("#owner-delete-summary").textContent = `${record.label || record.record_type} · ${record.details || record.record_type}`;
    qs("#owner-delete-reason").value = "";
    qs("#owner-delete-password").value = "";
    dialog.showModal();
  }

  try {
    const session = await getSession();
    if (!session) {
      showMessage(qs("#global-message"), "Sign in with the designated owner account to continue.", true);
      return;
    }
    const { data: isOwner, error: ownerError } = await db.rpc("current_user_is_portal_owner");
    if (ownerError) throw ownerError;
    if (isOwner !== true) {
      showMessage(qs("#global-message"), "Owner access is required. This action is recorded and enforced by Supabase.", true);
      return;
    }
    content.hidden = false;
    await Promise.all([loadRecords(true), loadDeletionHistory()]);
    category.addEventListener("change", () => loadRecords(true));
    let searchTimer;
    qs("#owner-search").addEventListener("input", () => {
      clearTimeout(searchTimer);
      searchTimer = setTimeout(() => loadRecords(true), 250);
    });
    qs("#owner-record-more").onclick = () => loadRecords(false);
    qs("#owner-delete-cancel").onclick = () => dialog.close();
    dialog.addEventListener("close", () => {
      qs("#owner-delete-password").value = "";
      pendingRecord = null;
    });
    qs("#owner-delete-form").addEventListener("submit", async event => {
      event.preventDefault();
      if (!pendingRecord) return;
      const reason = qs("#owner-delete-reason").value.trim();
      const passwordInput = qs("#owner-delete-password");
      const password = passwordInput.value;
      if (!reason) return showMessage(qs("#global-message"), "A reason is required for every deletion.", true);
      const button = qs("#owner-delete-confirm");
      button.disabled = true;
      let deleteError;
      try {
        const result = await db.functions.invoke("owner-delete-record", {
          body: {
            password,
            record_type: pendingRecord.record_type,
            record_key: pendingRecord.record_key,
            reason
          }
        });
        deleteError = result.error;
        const response = result.error?.context;
        if (result.error && response && typeof response.clone === "function") {
          const payload = await response.clone().json().catch(() => null);
          if (typeof payload?.error === "string") deleteError = new Error(payload.error);
        }
      } catch (requestError) {
        deleteError = requestError;
      }
      button.disabled = false;
      passwordInput.value = "";
      if (deleteError) return showMessage(qs("#global-message"), deleteError.message || String(deleteError), true);
      dialog.close();
      pendingRecord = null;
      showMessage(qs("#global-message"), "Record permanently deleted. The protected deletion trail was updated.");
      await Promise.all([loadRecords(true), loadDeletionHistory()]);
    });
  } catch (error) {
    showMessage(qs("#global-message"), error.message || String(error), true);
  }
});
