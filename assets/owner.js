document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, showMessage, getSession } = window.BA;
  const content = qs("#owner-access");
  const category = qs("#owner-category");
  const recordsBody = qs("#owner-record-rows");
  const historyBody = qs("#owner-deletion-history");
  const dialog = qs("#owner-delete-dialog");
  const selectLoaded = qs("#owner-select-loaded");
  const selectedCount = qs("#owner-selected-count");
  const deleteSelected = qs("#owner-delete-selected");
  const clearSelection = qs("#owner-clear-selection");
  const maxBatchSize = 50;
  let records = [];
  let offset = 0;
  let pendingRecords = [];
  let loading = false;
  const selectedRecordIds = new Set();
  const pageSize = 100;

  function recordIdentity(record) {
    const canonicalJson = value => {
      if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
      if (value && typeof value === "object") {
        return `{${Object.keys(value).sort().map(key =>
          `${JSON.stringify(key)}:${canonicalJson(value[key])}`
        ).join(",")}}`;
      }
      return JSON.stringify(value);
    };
    return `${record.record_type}:${canonicalJson(record.record_key)}`;
  }

  function updateSelectionControls() {
    const selectedLoadedCount = records.filter(record =>
      selectedRecordIds.has(recordIdentity(record))
    ).length;
    selectedCount.textContent = `${selectedRecordIds.size} / ${maxBatchSize} selected`;
    deleteSelected.disabled = selectedRecordIds.size === 0;
    clearSelection.disabled = selectedRecordIds.size === 0;
    selectLoaded.checked = records.length > 0 && selectedLoadedCount === records.length;
    selectLoaded.indeterminate = selectedLoadedCount > 0 && selectedLoadedCount < records.length;
  }

  function showRows(rows) {
    recordsBody.innerHTML = rows.length ? rows.map((record, index) => `
      <tr><td><input type="checkbox" data-select-record="${index}" aria-label="Select record ${index + 1}" ${selectedRecordIds.has(recordIdentity(record)) ? "checked" : ""}></td>
      <td><strong>${escapeHtml(record.label || record.record_type)}</strong><small>${escapeHtml(record.record_type)}</small></td>
      <td>${escapeHtml(record.details || "")}</td><td class="tabular-nums">${record.occurred_at ? new Date(record.occurred_at).toLocaleString() : "—"}</td>
      <td><button class="button danger" type="button" data-delete-record="${index}">Delete</button></td></tr>
    `).join("") : '<tr><td colspan="5"><div class="empty-state">No matching records.</div></td></tr>';
    recordsBody.querySelectorAll("[data-select-record]").forEach(input => {
      input.onchange = () => {
        const record = rows[Number(input.dataset.selectRecord)];
        const identity = recordIdentity(record);
        if (input.checked && !selectedRecordIds.has(identity) && selectedRecordIds.size >= maxBatchSize) {
          input.checked = false;
          showMessage(qs("#global-message"), `You can select up to ${maxBatchSize} records at a time.`, true);
          return;
        }
        if (input.checked) selectedRecordIds.add(identity);
        else selectedRecordIds.delete(identity);
        updateSelectionControls();
      };
    });
    recordsBody.querySelectorAll("[data-delete-record]").forEach(button => {
      button.onclick = () => openDeleteDialog([rows[Number(button.dataset.deleteRecord)]]);
    });
    updateSelectionControls();
  }

  async function loadRecords(reset) {
    if (loading) return;
    loading = true;
    if (reset) {
      offset = 0;
      records = [];
      selectedRecordIds.clear();
      updateSelectionControls();
      recordsBody.innerHTML = '<tr><td colspan="5"><div class="skeleton-row"></div></td></tr>';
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
      recordsBody.innerHTML = `<tr><td colspan="5">${escapeHtml(requestError?.message || String(requestError))}</td></tr>`;
      return;
    }
    loading = false;
    const { data, error } = result;
    if (error) {
      recordsBody.innerHTML = `<tr><td colspan="5">${escapeHtml(error.message)}</td></tr>`;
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

  function openDeleteDialog(recordsToDelete) {
    pendingRecords = recordsToDelete;
    const isBatch = recordsToDelete.length > 1;
    qs("#owner-delete-title").textContent = isBatch
      ? `Confirm deletion of ${recordsToDelete.length} records`
      : "Confirm permanent deletion";
    qs("#owner-delete-summary").textContent = recordsToDelete.map((record, index) =>
      `${index + 1}. ${record.label || record.record_type} (${record.record_type})${record.details ? ` — ${record.details}` : ""}`
    ).join("\n");
    qs("#owner-delete-reason").value = "";
    qs("#owner-delete-password").value = "";
    qs("#owner-delete-confirm").textContent = isBatch
      ? `Delete ${recordsToDelete.length} permanently`
      : "Delete permanently";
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
    selectLoaded.addEventListener("change", () => {
      if (selectLoaded.checked) {
        for (const record of records) {
          const identity = recordIdentity(record);
          if (!selectedRecordIds.has(identity) && selectedRecordIds.size >= maxBatchSize) {
            showMessage(qs("#global-message"), `You can select up to ${maxBatchSize} records at a time.`, true);
            break;
          }
          selectedRecordIds.add(identity);
        }
      } else {
        records.forEach(record => selectedRecordIds.delete(recordIdentity(record)));
      }
      showRows(records);
    });
    deleteSelected.onclick = () => {
      const selectedRecords = records.filter(record => selectedRecordIds.has(recordIdentity(record)));
      if (selectedRecords.length !== selectedRecordIds.size) {
        showMessage(qs("#global-message"), "Some selected records are no longer loaded. Clear the selection and select them again.", true);
        return;
      }
      if (selectedRecords.length > 0) openDeleteDialog(selectedRecords);
    };
    clearSelection.onclick = () => {
      selectedRecordIds.clear();
      showRows(records);
    };
    qs("#owner-delete-cancel").onclick = () => dialog.close();
    dialog.addEventListener("close", () => {
      qs("#owner-delete-password").value = "";
      pendingRecords = [];
    });
    qs("#owner-delete-form").addEventListener("submit", async event => {
      event.preventDefault();
      if (pendingRecords.length === 0) return;
      const reason = qs("#owner-delete-reason").value.trim();
      const passwordInput = qs("#owner-delete-password");
      const password = passwordInput.value;
      if (!reason) return showMessage(qs("#global-message"), "A reason is required for every deletion.", true);
      const button = qs("#owner-delete-confirm");
      const completedRecords = pendingRecords;
      const requestBody = {
        password,
        reason,
        ...(completedRecords.length === 1
          ? {
            record_type: completedRecords[0].record_type,
            record_key: completedRecords[0].record_key
          }
          : {
            records: completedRecords.map(record => ({
              record_type: record.record_type,
              record_key: record.record_key
            }))
          })
      };
      button.disabled = true;
      const originalButtonText = button.textContent;
      button.textContent = "Deleting…";
      let deleteError;
      let deletionData;
      try {
        const result = await db.functions.invoke("owner-delete-record", { body: requestBody });
        deleteError = result.error;
        deletionData = result.data;
        const response = result.error?.context;
        if (result.error && response && typeof response.clone === "function") {
          const payload = await response.clone().json().catch(() => null);
          if (typeof payload?.error === "string") deleteError = new Error(payload.error);
        }
      } catch (requestError) {
        deleteError = requestError;
      } finally {
        button.disabled = false;
        button.textContent = originalButtonText;
        passwordInput.value = "";
      }
      if (deleteError) return showMessage(qs("#global-message"), deleteError.message || String(deleteError), true);

      dialog.close();
      selectedRecordIds.clear();
      if (Array.isArray(deletionData?.results)) {
        const failed = deletionData.results.filter(outcome => !outcome.deleted);
        const recordByIdentity = new Map(completedRecords.map(record => [recordIdentity(record), record]));
        const details = failed.slice(0, 5).map(outcome => {
          const record = recordByIdentity.get(recordIdentity(outcome));
          return `${record?.label || outcome.record_type}: ${outcome.error || "Deletion failed."}`;
        });
        const remainingFailures = failed.length - details.length;
        const failureText = details.length
          ? ` Failed: ${details.join("; ")}${remainingFailures > 0 ? `; and ${remainingFailures} more.` : ""}`
          : "";
        showMessage(
          qs("#global-message"),
          `Deleted ${deletionData.deleted_count} of ${deletionData.results.length} selected records.${failureText}`,
          failed.length > 0
        );
      } else {
        showMessage(qs("#global-message"), "Record permanently deleted. The protected deletion trail was updated.");
      }
      await Promise.all([loadRecords(true), loadDeletionHistory()]);
    });
  } catch (error) {
    showMessage(qs("#global-message"), error.message || String(error), true);
  }
});
