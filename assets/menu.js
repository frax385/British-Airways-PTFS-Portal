document.addEventListener("DOMContentLoaded", async () => {
  const { db, qs, escapeHtml, money, showMessage, getSession } = window.BA;
  const panel = qs("#meal-order-panel");
  const demoMode = new URLSearchParams(window.location.search).get("demo") === "1"
    && ["localhost", "127.0.0.1", "::1"].includes(window.location.hostname);
  if (demoMode) {
    const catalog = {
      "Economy": {
        "Drinks": { "Cola": 2, "Sprite": 2, "Coffee": 2, "Tea": 2, "Water": 2 },
        "Food": { "Chicken meal": 8, "Beef meal": 8, "Fish meal": 8, "Vegan meal": 8 },
        "Snacks": { "Chocolate bar": 3, "Crackers": 2 }
      },
      "Premium Economy": {
        "Drinks": { "Cola": 3, "Sprite": 3, "Orange juice": 3, "Apple juice": 3, "Hot chocolate": 3, "Sparkling water": 3 },
        "Food": { "Grilled chicken with herb rice": 14, "Braised beef with mashed potatoes": 14, "Baked fish with vegetables": 14, "Vegan pasta with roasted vegetables": 14 },
        "Desserts": { "Chocolate brownie": 5, "Cheesecake": 5 },
        "Snacks": { "Mixed nuts": 3, "Crackers": 3 }
      },
      "Business": {
        "Welcome Drink": { "Orange juice": 3, "Champagne": 8, "Sparkling water": 3, "Coffee or tea": 3 },
        "Drinks": { "Lemonade": 4, "Orange juice": 4, "Apple juice": 4, "Sparkling water": 5, "White wine": 8, "Champagne": 10, "Hot chocolate": 4 },
        "Food": { "Grilled chicken with creamy pasta": 25, "Braised beef with mashed potatoes": 25, "Salmon with rice and vegetables": 28, "Vegetarian lasagna": 22, "Vegan curry with rice": 20 },
        "Sides": { "Fresh salad": 6, "Bread roll with butter": 6 },
        "Desserts": { "Cheesecake": 8, "Chocolate cake": 8, "Fruit cup": 6 },
        "Snacks": { "Mixed nuts": 5, "Crackers": 3, "Pretzels": 4, "Chocolate bar": 4 }
      },
      "First Class": {
        "Welcome Drink": { "Orange juice": 0, "Champagne": 0, "Sparkling water": 0, "Coffee or tea": 0 },
        "Drinks": { "Lemonade": 0, "Orange juice": 0, "Apple juice": 0, "Mango juice": 0, "Sparkling water": 0, "Premium red wine": 0, "Premium white wine": 0, "Rose wine": 0, "Champagne": 0 },
        "Appetisers": { "Caesar salad": 0, "Tomato basil soup": 0, "Shrimp cocktail": 0, "Cheese and cracker plate": 0 },
        "Food": { "Wagyu beef filet with truffle mashed potatoes": 0, "Lobster thermidor with butter sauce": 0, "Truffle risotto with parmesan": 0, "Lamb rack with rosemary jus": 0, "Sushi and sashimi platter": 0 },
        "Sides": { "Truffle fries": 0, "Buttered asparagus": 0, "Saffron rice": 0, "Fresh artisan bread basket": 0, "Mediterranean couscous salad": 0 },
        "Desserts": { "Chocolate lava cake with vanilla ice cream": 0, "Mango and passion fruit cheesecake": 0, "Fresh tropical fruit platter": 0, "Fine cheese board with honey and nuts": 0, "Baklava with pistachio": 0 },
        "Snacks": { "Chocolate bar": 0, "Mixed nuts": 0, "Crackers": 0 }
      }
    };
    qs("#menu-flight-info").textContent = "BA204 · EGLL → KJFK · Seat 14A · In Air";
    showMessage(qs("#menu-message"), "Read-only demo. Choices and prices are sample data; orders cannot be submitted.");
    panel.innerHTML = `<article class="card menu-account"><strong>Sample wallet balance</strong><span>£2,400</span></article>
      <article class="card stack"><div class="field"><label for="demo-cabin">Boarding pass cabin</label><select id="demo-cabin">${Object.keys(catalog).map(cabin => `<option value="${escapeHtml(cabin)}" ${cabin === "Business" ? "selected" : ""}>${escapeHtml(cabin)}</option>`).join("")}</select></div>
      <p class="muted">Economy: one meal service. Premium Economy: two meal services and a complimentary snack between them. Business and First Class: repeat service rounds. First Class items are included.</p>
      <form id="demo-menu-form" class="stack"><div id="demo-menu-categories" class="menu-categories"></div><p id="demo-menu-total" class="product-price"></p><button class="button primary" type="submit" disabled>Place order · demo disabled</button></form></article>`;
    function renderDemoCabin() {
      const cabin = qs("#demo-cabin").value;
      const cabinMenu = catalog[cabin];
      qs("#demo-menu-categories").innerHTML = Object.entries(cabinMenu).map(([category, prices]) => {
        const slots = ["drinks", "snacks"].includes(category.toLowerCase()) ? 2 : 1;
        const choices = Array.from({ length: slots }, (_, index) => `<label class="field menu-choice"><span>${escapeHtml(category)}${slots === 2 ? ` choice ${index + 1}` : ""}</span>
          <select data-demo-category="${escapeHtml(category)}" aria-label="${escapeHtml(category)} choice ${index + 1}"><option value="">No selection</option>
          ${Object.entries(prices).map(([name, price]) => `<option value="${escapeHtml(name)}">${escapeHtml(name)} · ${cabin === "First Class" ? "Included" : money(price)}</option>`).join("")}</select></label>`).join("");
        return `<fieldset class="menu-category"><legend>${escapeHtml(category)}</legend><div class="menu-choice-grid">${choices}</div></fieldset>`;
      }).join("");
      const updateTotal = () => {
        const total = [...qs("#demo-menu-categories").querySelectorAll("[data-demo-category]")]
          .filter(select => select.value)
          .reduce((sum, select) => sum + Number(cabinMenu[select.dataset.demoCategory][select.value] || 0), 0);
        qs("#demo-menu-total").textContent = `Sample order total: ${money(total)}`;
      };
      qs("#demo-menu-categories").querySelectorAll("select").forEach(select => select.addEventListener("change", updateTotal));
      updateTotal();
    }
    qs("#demo-cabin").addEventListener("change", renderDemoCabin);
    qs("#demo-menu-form").addEventListener("submit", event => event.preventDefault());
    qs("#meal-order-history").innerHTML = '<div class="card empty-state">No sample orders placed. Live orders appear here after submission.</div>';
    renderDemoCabin();
    return;
  }
  const session = await getSession();
  if (!session) {
    showMessage(qs("#global-message"), "Log in with Discord to order onboard.", true);
    panel.innerHTML = '<div class="card empty-state">Sign in and open this page from an active boarding pass.</div>';
    return;
  }
  const bookingId = new URLSearchParams(window.location.search).get("booking_id");
  if (!bookingId) {
    panel.innerHTML = '<div class="card empty-state">Open the menu from a boarding pass to load your booking.</div>';
    return;
  }
  const [{ data: booking, error: bookingError }, { data: menuRows, error: menuError }] = await Promise.all([
    db.from("bookings").select("id,flight_id,ticket_class,seat_number,boarding_code,status,flight:flights(flight_number,origin,destination,status)")
      .eq("id", bookingId).eq("user_id", session.user.id).maybeSingle(),
    db.from("system_settings").select("setting_value").eq("setting_key", "inflight_menu").maybeSingle()
  ]);
  const initialError = bookingError || menuError;
  if (initialError) {
    showMessage(qs("#global-message"), initialError.message, true);
    return;
  }
  if (!booking) {
    panel.innerHTML = '<div class="card empty-state">That boarding pass is not available on this account.</div>';
    return;
  }
  const flight = Array.isArray(booking.flight) ? booking.flight[0] : booking.flight;
  qs("#menu-flight-info").textContent = `${flight?.flight_number || "Flight"} · ${flight?.origin || ""} → ${flight?.destination || ""} · Seat ${booking.seat_number} · ${booking.ticket_class}`;
  if (booking.status !== "Booked" || flight?.status !== "In Air") {
    panel.innerHTML = '<div class="card empty-state">Ordering opens after your flight is marked In Air and closes when it leaves that status.</div>';
    return;
  }
  const catalog = menuRows?.setting_value?.[booking.ticket_class];
  if (!catalog) {
    panel.innerHTML = '<div class="card empty-state">The menu for this cabin is not configured.</div>';
    return;
  }
  async function loadOrders() {
    const [{ data: orders, error: ordersError }, { data: wallet, error: walletError }] = await Promise.all([
      db.from("flight_menu_orders").select("id,order_kind,order_number,items,total_price,created_at")
        .eq("booking_id", booking.id).order("created_at"),
      db.from("users").select("wallet_balance").eq("id", session.user.id).single()
    ]);
    if (ordersError || walletError) {
      showMessage(qs("#menu-message"), (ordersError || walletError).message, true);
      return;
    }
    const meals = orders.filter(order => order.order_kind === "meal");
    const complimentary = orders.some(order => order.order_kind === "complimentary_snack");
    const orderLimit = booking.ticket_class === "Economy" ? 1 : booking.ticket_class === "Premium Economy" ? 2 : Infinity;
    const mealLimitReached = meals.length >= orderLimit;
    const menuName = category => category === "Welcome Drink" ? "Welcome drink"
      : category === "Appetisers" ? "Appetiser" : category;
    const renderHistory = () => {
      const history = qs("#meal-order-history");
      history.innerHTML = orders.length ? orders.map(order => {
        const selected = Object.entries(order.items || {}).flatMap(([category, items]) =>
          items.map(item => `${menuName(category)}: ${item}`)
        );
        const title = order.order_kind === "complimentary_snack"
          ? "Complimentary snack service"
          : `Meal service ${order.order_number}`;
        return `<article class="card menu-order-card"><div class="card-heading"><strong>${escapeHtml(title)}</strong><span class="status-pill status-open">${money(order.total_price)}</span></div>
          <p>${selected.map(escapeHtml).join(" · ")}</p><small class="muted">${new Date(order.created_at).toLocaleString()}</small></article>`;
      }).join("") : '<div class="card empty-state">No onboard orders have been placed.</div>';
    };
    const options = Object.entries(catalog);
    const renderSelect = (category, prices, slot) => `<label class="field menu-choice"><span>${escapeHtml(menuName(category))}${slot ? ` ${slot}` : ""}</span><select data-menu-category="${escapeHtml(category)}" aria-label="${escapeHtml(category)} ${slot || ""}">
      <option value="">No selection</option>${Object.entries(prices).map(([name,price]) => `<option value="${escapeHtml(name)}">${escapeHtml(name)} · ${booking.ticket_class === "First Class" ? "Included" : money(price)}</option>`).join("")}</select></label>`;
    const regularMarkup = options.map(([category, prices]) => {
      const slots = category.toLowerCase() === "drinks" || category.toLowerCase() === "snacks" ? 2 : 1;
      return `<fieldset class="menu-category"><legend>${escapeHtml(menuName(category))}</legend><div class="menu-choice-grid">
        ${Array.from({ length: slots }, (_, index) => renderSelect(category, prices, slots === 2 ? `choice ${index + 1}` : "")).join("")}
      </div></fieldset>`;
    }).join("");
    const mealActionText = booking.ticket_class === "Premium Economy"
      ? `Place meal service ${meals.length + 1} of 2` : `Place ${booking.ticket_class} order`;
    const needsSnackBeforeSecondMeal = booking.ticket_class === "Premium Economy" && meals.length === 1 && !complimentary;
    const mealForm = mealLimitReached
      ? `<p class="muted">${booking.ticket_class} meal-order limit reached for this flight.</p>`
      : needsSnackBeforeSecondMeal
        ? '<p class="muted">Claim your complimentary snack before placing the second meal service.</p>'
      : `<form id="meal-order-form" class="card stack"><div><p class="eyebrow">${escapeHtml(mealActionText)}</p><h2>Choose your items</h2>
          <p class="muted">${booking.ticket_class === "First Class" ? "All items are included. You may request unlimited service rounds." : "Choose up to one item per category, except up to two drinks and two snacks."}</p></div>
          <div class="menu-categories">${regularMarkup}</div><p id="menu-total" class="product-price">Order total: £0</p>
          <button class="button primary" type="submit">${escapeHtml(mealActionText)}</button></form>`;
    const canClaimSnack = booking.ticket_class === "Premium Economy" && meals.length === 1 && !complimentary;
    const snackItems = catalog.Snacks || {};
    const complimentaryMarkup = canClaimSnack
      ? `<form id="complimentary-snack-form" class="card stack"><div><p class="eyebrow">Between meal services</p><h2>Complimentary snack</h2><p class="muted">Choose one free snack before your second meal service.</p></div>
          ${renderSelect("Snacks", snackItems, "")}<button class="button" type="submit">Claim complimentary snack</button></form>`
      : "";
    panel.innerHTML = `<article class="card menu-account"><strong>Wallet balance</strong><span>${money(wallet.wallet_balance)}</span></article>${mealForm}${complimentaryMarkup}`;
    if (qs("#menu-total")) qs("#menu-total").textContent = `Order total: ${money(0)}`;
    const recalculate = () => {
      const selectedValues = [...panel.querySelectorAll("#meal-order-form [data-menu-category]")].filter(select => select.value);
      const total = selectedValues.reduce((sum,select) => sum + Number(catalog[select.dataset.menuCategory][select.value] || 0),0);
      qs("#menu-total").textContent = `Order total: ${money(booking.ticket_class === "First Class" ? 0 : total)}`;
    };
    panel.querySelectorAll("#meal-order-form [data-menu-category]").forEach(select => select.addEventListener("change", recalculate));
    qs("#meal-order-form")?.addEventListener("submit", async event => {
      event.preventDefault();
      const button = event.currentTarget.querySelector("button[type=submit]");
      const selected = {};
      for (const select of event.currentTarget.querySelectorAll("[data-menu-category]")) {
        if (!select.value) continue;
        const category = select.dataset.menuCategory;
        (selected[category] ||= []).push(select.value);
      }
      button.disabled = true;
      const { data, error } = await db.rpc("place_flight_menu_order", {
        target_booking: booking.id, selected_items: selected, order_kind: "meal"
      });
      if (error) {
        button.disabled = false;
        return showMessage(qs("#menu-message"), error.message, true);
      }
      showMessage(qs("#menu-message"), `Order submitted for ${money(data.total_price)}.`);
      await loadOrders();
    });
    qs("#complimentary-snack-form")?.addEventListener("submit", async event => {
      event.preventDefault();
      const button = event.currentTarget.querySelector("button[type=submit]");
      const snack = event.currentTarget.querySelector("[data-menu-category]").value;
      if (!snack) return showMessage(qs("#menu-message"), "Choose a snack first.", true);
      button.disabled = true;
      const { error } = await db.rpc("place_flight_menu_order", {
        target_booking: booking.id, selected_items: { Snacks: [snack] }, order_kind: "complimentary_snack"
      });
      if (error) {
        button.disabled = false;
        return showMessage(qs("#menu-message"), error.message, true);
      }
      showMessage(qs("#menu-message"), "Complimentary snack requested.");
      await loadOrders();
    });
    renderHistory();
  }
  await loadOrders();
});
